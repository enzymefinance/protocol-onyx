// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <security@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IBytes32List} from "src/infra/lists/bytes32-list/IBytes32List.sol";
import {StorageHelpersLib} from "src/utils/StorageHelpersLib.sol";

/// @title Bytes32ListBase Contract
/// @author Enzyme Foundation <security@enzyme.finance>
/// @notice A base contract for managing a list of bytes32 values
abstract contract Bytes32ListBase is IBytes32List {
    //==================================================================================================================
    // Storage
    //==================================================================================================================

    bytes32 private constant BYTES32_LIST_BASE_STORAGE_LOCATION =
        0x2bf8cf40e530bc4eb347023b3e059831297e87f287dd078b38ea3dc875924900;
    string private constant BYTES32_LIST_BASE_STORAGE_LOCATION_ID = "Bytes32ListBase";

    /// @custom:storage-location erc7201:enzyme.Bytes32ListBase
    /// @param itemToIsInList Mapping of items to their list membership status
    struct Bytes32ListBaseStorage {
        mapping(bytes32 => bool) itemToIsInList;
    }

    function __getBytes32ListBaseStorage() internal pure returns (Bytes32ListBaseStorage storage $) {
        bytes32 location = BYTES32_LIST_BASE_STORAGE_LOCATION;
        assembly {
            $.slot := location
        }
    }

    //==================================================================================================================
    // Events
    //==================================================================================================================

    event ItemAdded(bytes32 item);

    event ItemRemoved(bytes32 item);

    //==================================================================================================================
    // Errors
    //==================================================================================================================

    error Bytes32List__Unauthorized();

    error Bytes32List__AddToList__ItemAlreadyInList();

    error Bytes32List__RemoveFromList__ItemNotInList();

    //==================================================================================================================
    // Modifiers
    //==================================================================================================================

    modifier onlyAuth() {
        require(isAuth(msg.sender), Bytes32List__Unauthorized());
        _;
    }

    //==================================================================================================================
    // Constructor
    //==================================================================================================================

    constructor() {
        StorageHelpersLib.verifyErc7201LocationForId({
            _location: BYTES32_LIST_BASE_STORAGE_LOCATION, _id: BYTES32_LIST_BASE_STORAGE_LOCATION_ID
        });
    }

    //==================================================================================================================
    // List management
    //==================================================================================================================

    /// @notice Adds items to a given list
    /// @param _items The items to add to the list
    function addToList(bytes32[] calldata _items) external onlyAuth {
        for (uint256 i; i < _items.length; i++) {
            bytes32 item = _items[i];
            require(!isInList(item), Bytes32List__AddToList__ItemAlreadyInList());

            Bytes32ListBaseStorage storage $ = __getBytes32ListBaseStorage();
            $.itemToIsInList[item] = true;

            emit ItemAdded(item);
        }
    }

    /// @notice Removes items from a given list
    /// @param _items The items to remove from the list
    function removeFromList(bytes32[] calldata _items) external onlyAuth {
        for (uint256 i; i < _items.length; i++) {
            bytes32 item = _items[i];
            require(isInList(item), Bytes32List__RemoveFromList__ItemNotInList());

            Bytes32ListBaseStorage storage $ = __getBytes32ListBaseStorage();
            $.itemToIsInList[item] = false;

            emit ItemRemoved(item);
        }
    }

    //==================================================================================================================
    // Required: IBytes32List
    //==================================================================================================================

    /// @inheritdoc IBytes32List
    function isInList(bytes32 _item) public view returns (bool) {
        return __getBytes32ListBaseStorage().itemToIsInList[_item];
    }

    //==================================================================================================================
    // Virtual functions
    //==================================================================================================================

    /// @dev True if a given account can add and remove items from the list
    function isAuth(address _who) public view virtual returns (bool);
}
