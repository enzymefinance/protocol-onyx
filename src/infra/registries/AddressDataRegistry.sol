// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <security@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {StorageHelpersLib} from "src/utils/StorageHelpersLib.sol";

/// @title AddressDataRegistry Contract
/// @author Enzyme Foundation <security@enzyme.finance>
/// @notice Owner-managed registry of opaque data keyed by address
contract AddressDataRegistry is Ownable2StepUpgradeable {
    using EnumerableSet for EnumerableSet.AddressSet;

    //==================================================================================================================
    // Types
    //==================================================================================================================

    /// @param account The account the data is registered for
    /// @param data The opaque data
    struct Entry {
        address account;
        bytes data;
    }

    //==================================================================================================================
    // Storage
    //==================================================================================================================

    bytes32 private constant ADDRESS_DATA_REGISTRY_STORAGE_LOCATION =
        0xb3330aaa2de8e81294a21ebef219bdf4a910cae3c68c5375736e8b92479dc300;
    string private constant ADDRESS_DATA_REGISTRY_STORAGE_LOCATION_ID = "AddressDataRegistry";

    /// @custom:storage-location erc7201:enzyme.AddressDataRegistry
    /// @param accounts The set of registered accounts
    /// @param accountToData Mapping of accounts to their data
    struct AddressDataRegistryStorage {
        EnumerableSet.AddressSet accounts;
        mapping(address => bytes) accountToData;
    }

    function __getAddressDataRegistryStorage() private pure returns (AddressDataRegistryStorage storage $) {
        bytes32 location = ADDRESS_DATA_REGISTRY_STORAGE_LOCATION;
        assembly {
            $.slot := location
        }
    }

    //==================================================================================================================
    // Events
    //==================================================================================================================

    event DataSet(address indexed account, bytes data);

    event DataRemoved(address indexed account);

    //==================================================================================================================
    // Errors
    //==================================================================================================================

    error AddressDataRegistry__EntryNotFound();

    error AddressDataRegistry__SetData__AccountCannotBeZero();

    error AddressDataRegistry__SetData__DataCannotBeEmpty();

    //==================================================================================================================
    // Constructor
    //==================================================================================================================

    constructor() {
        StorageHelpersLib.verifyErc7201LocationForId({
            _location: ADDRESS_DATA_REGISTRY_STORAGE_LOCATION, _id: ADDRESS_DATA_REGISTRY_STORAGE_LOCATION_ID
        });
        _disableInitializers();
    }

    //==================================================================================================================
    // Initialize
    //==================================================================================================================

    function init(address _owner) external initializer {
        __Ownable_init({initialOwner: _owner});
    }

    //==================================================================================================================
    // Data management (access: owner)
    //==================================================================================================================

    /// @notice Adds or replaces the data for `_account`
    /// @param _account The account
    /// @param _data The opaque data
    function setData(address _account, bytes calldata _data) external onlyOwner {
        require(_account != address(0), AddressDataRegistry__SetData__AccountCannotBeZero());
        require(_data.length > 0, AddressDataRegistry__SetData__DataCannotBeEmpty());

        AddressDataRegistryStorage storage $ = __getAddressDataRegistryStorage();
        $.accounts.add(_account);
        $.accountToData[_account] = _data;

        emit DataSet(_account, _data);
    }

    /// @notice Removes the data for `_account`
    /// @param _account The account
    function removeData(address _account) external onlyOwner {
        AddressDataRegistryStorage storage $ = __getAddressDataRegistryStorage();
        require($.accounts.remove(_account), AddressDataRegistry__EntryNotFound());

        delete $.accountToData[_account];

        emit DataRemoved(_account);
    }

    //==================================================================================================================
    // State getters
    //==================================================================================================================

    /// @notice Gets every entry, in one call
    function getEntries() external view returns (Entry[] memory entries_) {
        return __getEntries({_start: 0, _end: getEntriesCount()});
    }

    /// @notice Gets a page of entries
    /// @param _offset The index of the first entry in the page
    /// @param _limit The maximum number of entries in the page
    /// @return entries_ The entries in `[_offset, min(_offset + _limit, count))`, or empty if `_offset >= count`
    /// @dev Out-of-range arguments clamp and never revert. Entries come back in set order, the same order as
    /// `getEntries()`. `removeData` swap-and-pops, so a removal between two page reads can shift entries across
    /// pages: callers must read every page at the same block. The contract does not guard consistency across pages.
    function getEntriesPage(uint256 _offset, uint256 _limit) external view returns (Entry[] memory entries_) {
        uint256 count = getEntriesCount();
        if (_offset >= count) return new Entry[](0);

        // Compare against the remaining count so `_offset + _limit` can never overflow
        uint256 end = _limit > count - _offset ? count : _offset + _limit;

        return __getEntries({_start: _offset, _end: end});
    }

    /// @notice Gets the number of entries
    /// @return count_ The number of entries
    function getEntriesCount() public view returns (uint256 count_) {
        return __getAddressDataRegistryStorage().accounts.length();
    }

    /// @notice Gets the data for `_account`
    /// @return data_ The data, or empty if `_account` is not registered
    function getData(address _account) external view returns (bytes memory data_) {
        return __getAddressDataRegistryStorage().accountToData[_account];
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev Gets the entries in `[_start, _end)`, in set order. Callers must ensure `_start <= _end <= count`.
    function __getEntries(uint256 _start, uint256 _end) private view returns (Entry[] memory entries_) {
        AddressDataRegistryStorage storage $ = __getAddressDataRegistryStorage();

        entries_ = new Entry[](_end - _start);
        for (uint256 i; i < entries_.length; i++) {
            address account = $.accounts.at(_start + i);
            entries_[i] = Entry({account: account, data: $.accountToData[account]});
        }
    }
}
