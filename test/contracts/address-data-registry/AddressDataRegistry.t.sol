// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {AddressDataRegistry} from "src/infra/registries/AddressDataRegistry.sol";
import {TestHelpers} from "test/utils/TestHelpers.sol";

contract AddressDataRegistryTest is TestHelpers {
    uint256 constant SEEDED_ENTRIES_COUNT = 5;

    address owner = makeAddr("owner");
    address randomUser = makeAddr("randomUser");
    address account = makeAddr("account");
    bytes data = hex"c0ffee";

    AddressDataRegistry registry;

    // Entries seeded by `__seedEntries()`, in set order
    address[] seededAccounts;
    bytes[] seededData;

    function setUp() public {
        registry = __deployRegistry();
        registry.init({_owner: owner});
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    function __deployRegistry() internal returns (AddressDataRegistry registry_) {
        registry_ = new AddressDataRegistry();
        reenableInitializers(address(registry_));
    }

    function __setData(address _account, bytes memory _data) internal {
        vm.prank(owner);
        registry.setData(_account, _data);
    }

    function __seedEntries() internal {
        for (uint256 i; i < SEEDED_ENTRIES_COUNT; i++) {
            address seededAccount = makeAddr(string.concat("seededAccount", vm.toString(i)));
            bytes memory seededDatum = abi.encodePacked("data", i);

            __setData(seededAccount, seededDatum);

            seededAccounts.push(seededAccount);
            seededData.push(seededDatum);
        }
    }

    /// @dev Asserts `_entries` equals the seeded entries in `[_start, _start + _entries.length)`
    function __assertSeededEntries(AddressDataRegistry.Entry[] memory _entries, uint256 _start, uint256 _expectedLength)
        internal
        view
    {
        assertEq(_entries.length, _expectedLength, "entries length mismatch");
        for (uint256 i; i < _entries.length; i++) {
            assertEq(_entries[i].account, seededAccounts[_start + i], "entry account mismatch");
            assertEq(_entries[i].data, seededData[_start + i], "entry data mismatch");
        }
    }

    //==================================================================================================================
    // Tests
    //==================================================================================================================

    function test_WhenDeploying() external {
        // It should disable initializers on the implementation.
        AddressDataRegistry implementation = new AddressDataRegistry();

        vm.expectRevert({revertData: Initializable.InvalidInitialization.selector, reverter: address(implementation)});

        implementation.init({_owner: owner});
    }

    modifier whenCallingInit() {
        _;
    }

    function test_GivenTheContractIsAlreadyInitialized() external whenCallingInit {
        // It should revert with {InvalidInitialization}.
        vm.expectRevert({revertData: Initializable.InvalidInitialization.selector, reverter: address(registry)});

        registry.init({_owner: randomUser});
    }

    function test_GivenTheContractIsNotInitialized() external whenCallingInit {
        // It should set the owner.
        AddressDataRegistry uninitializedRegistry = __deployRegistry();

        uninitializedRegistry.init({_owner: owner});

        assertEq(uninitializedRegistry.owner(), owner, "owner not set");
    }

    modifier whenCallingSetData() {
        _;
    }

    function test_WhenTheCallerIsNotTheOwner_WhenCallingSetData() external whenCallingSetData {
        // It should revert with {OwnableUnauthorizedAccount}.
        vm.expectRevert({
            revertData: abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, randomUser),
            reverter: address(registry)
        });

        vm.prank(randomUser);
        registry.setData(account, data);
    }

    modifier whenTheCallerIsTheOwner() {
        _;
    }

    function test_WhenTheAccountIsTheZeroAddress() external whenCallingSetData whenTheCallerIsTheOwner {
        // It should revert with {AddressDataRegistry__SetData__AccountCannotBeZero}.
        vm.expectRevert({
            revertData: AddressDataRegistry.AddressDataRegistry__SetData__AccountCannotBeZero.selector,
            reverter: address(registry)
        });

        vm.prank(owner);
        registry.setData(address(0), data);
    }

    modifier whenTheAccountIsNotTheZeroAddress() {
        _;
    }

    function test_WhenTheDataIsEmpty()
        external
        whenCallingSetData
        whenTheCallerIsTheOwner
        whenTheAccountIsNotTheZeroAddress
    {
        // It should revert with {AddressDataRegistry__SetData__DataCannotBeEmpty}.
        vm.expectRevert({
            revertData: AddressDataRegistry.AddressDataRegistry__SetData__DataCannotBeEmpty.selector,
            reverter: address(registry)
        });

        vm.prank(owner);
        registry.setData(account, "");
    }

    modifier whenTheDataIsNotEmpty() {
        _;
    }

    function test_GivenTheAccountIsNotRegistered()
        external
        whenCallingSetData
        whenTheCallerIsTheOwner
        whenTheAccountIsNotTheZeroAddress
        whenTheDataIsNotEmpty
    {
        // It should emit a {DataSet} event.
        vm.expectEmit(address(registry));
        emit AddressDataRegistry.DataSet({account: account, data: data});

        vm.prank(owner);
        registry.setData(account, data);

        // It should add the account.
        AddressDataRegistry.Entry[] memory entries = registry.getEntries();
        assertEq(entries.length, 1, "entries length mismatch");
        assertEq(entries[0].account, account, "account not added");

        // It should increment the entries count.
        assertEq(registry.getEntriesCount(), 1, "entries count not incremented");

        // It should store the data.
        assertEq(registry.getData(account), data, "data not stored");
    }

    function test_GivenTheAccountIsAlreadyRegistered()
        external
        whenCallingSetData
        whenTheCallerIsTheOwner
        whenTheAccountIsNotTheZeroAddress
        whenTheDataIsNotEmpty
    {
        __setData(account, data);
        bytes memory newData = hex"beef";

        // It should emit a {DataSet} event.
        vm.expectEmit(address(registry));
        emit AddressDataRegistry.DataSet({account: account, data: newData});

        vm.prank(owner);
        registry.setData(account, newData);

        // It should not change the entries count.
        assertEq(registry.getEntriesCount(), 1, "entries count changed");

        // It should replace the data.
        assertEq(registry.getData(account), newData, "data not replaced");
    }

    modifier whenCallingRemoveData() {
        _;
    }

    function test_WhenTheCallerIsNotTheOwner_WhenCallingRemoveData() external whenCallingRemoveData {
        // It should revert with {OwnableUnauthorizedAccount}.
        __setData(account, data);

        vm.expectRevert({
            revertData: abi.encodeWithSelector(OwnableUpgradeable.OwnableUnauthorizedAccount.selector, randomUser),
            reverter: address(registry)
        });

        vm.prank(randomUser);
        registry.removeData(account);
    }

    function test_GivenTheAccountIsNotRegistered_WhenTheCallerIsTheOwner()
        external
        whenCallingRemoveData
        whenTheCallerIsTheOwner
    {
        // It should revert with {AddressDataRegistry__EntryNotFound}.
        vm.expectRevert({
            revertData: AddressDataRegistry.AddressDataRegistry__EntryNotFound.selector, reverter: address(registry)
        });

        vm.prank(owner);
        registry.removeData(account);
    }

    function test_GivenTheAccountIsRegistered() external whenCallingRemoveData whenTheCallerIsTheOwner {
        __setData(account, data);
        address otherAccount = makeAddr("otherAccount");
        bytes memory otherData = hex"beef";
        __setData(otherAccount, otherData);

        // It should emit a {DataRemoved} event.
        vm.expectEmit(address(registry));
        emit AddressDataRegistry.DataRemoved({account: account});

        vm.prank(owner);
        registry.removeData(account);

        // It should remove the account.
        AddressDataRegistry.Entry[] memory entries = registry.getEntries();
        assertEq(entries.length, 1, "entries length mismatch");
        assertEq(entries[0].account, otherAccount, "account not removed");
        assertEq(entries[0].data, otherData, "other account data changed");

        // It should decrement the entries count.
        assertEq(registry.getEntriesCount(), 1, "entries count not decremented");

        // It should delete the data.
        assertEq(registry.getData(account).length, 0, "data not deleted");
    }

    modifier whenCallingGetEntries() {
        _;
    }

    function test_GivenThereAreNoEntries() external view whenCallingGetEntries {
        // It should return an empty array.
        assertEq(registry.getEntries().length, 0, "entries not empty");
    }

    function test_GivenThereAreEntries() external whenCallingGetEntries {
        // It should return every entry in set order.
        __seedEntries();

        __assertSeededEntries({_entries: registry.getEntries(), _start: 0, _expectedLength: SEEDED_ENTRIES_COUNT});
    }

    modifier whenCallingGetEntriesPage() {
        __seedEntries();
        _;
    }

    function test_WhenTheOffsetIsAtOrBeyondTheEntriesCount() external whenCallingGetEntriesPage {
        // It should return an empty array.
        assertEq(
            registry.getEntriesPage({_offset: SEEDED_ENTRIES_COUNT, _limit: 1}).length, 0, "page at count not empty"
        );
        assertEq(
            registry.getEntriesPage({_offset: SEEDED_ENTRIES_COUNT + 1, _limit: 1}).length,
            0,
            "page beyond count not empty"
        );
        assertEq(
            registry.getEntriesPage({_offset: type(uint256).max, _limit: type(uint256).max}).length,
            0,
            "page at max offset not empty"
        );
    }

    modifier whenTheOffsetIsBelowTheEntriesCount() {
        _;
    }

    function test_WhenTheLimitIsZero() external whenCallingGetEntriesPage whenTheOffsetIsBelowTheEntriesCount {
        // It should return an empty array.
        assertEq(registry.getEntriesPage({_offset: 1, _limit: 0}).length, 0, "page with zero limit not empty");
    }

    function test_WhenTheOffsetPlusLimitIsWithinTheEntriesCount()
        external
        whenCallingGetEntriesPage
        whenTheOffsetIsBelowTheEntriesCount
    {
        // It should return limit entries starting at the offset.
        uint256 offset = 1;
        uint256 limit = 3;

        __assertSeededEntries({
            _entries: registry.getEntriesPage({_offset: offset, _limit: limit}), _start: offset, _expectedLength: limit
        });
    }

    function test_WhenTheOffsetPlusLimitExceedsTheEntriesCount()
        external
        whenCallingGetEntriesPage
        whenTheOffsetIsBelowTheEntriesCount
    {
        // It should return the entries from the offset to the end.
        uint256 offset = 3;
        uint256 limit = 10;

        __assertSeededEntries({
            _entries: registry.getEntriesPage({_offset: offset, _limit: limit}),
            _start: offset,
            _expectedLength: SEEDED_ENTRIES_COUNT - offset
        });
    }

    function test_WhenTheLimitIsTheMaxUint256() external whenCallingGetEntriesPage whenTheOffsetIsBelowTheEntriesCount {
        // It should not overflow and return the entries from the offset to the end.
        uint256 offset = 2;

        __assertSeededEntries({
            _entries: registry.getEntriesPage({_offset: offset, _limit: type(uint256).max}),
            _start: offset,
            _expectedLength: SEEDED_ENTRIES_COUNT - offset
        });
    }

    function test_WhenReadingEveryPageInSequence()
        external
        whenCallingGetEntriesPage
        whenTheOffsetIsBelowTheEntriesCount
    {
        // It should match the result of getEntries.
        AddressDataRegistry.Entry[] memory allEntries = registry.getEntries();
        uint256 pageSize = 2;

        uint256 readCount;
        for (uint256 offset; offset < allEntries.length; offset += pageSize) {
            AddressDataRegistry.Entry[] memory page = registry.getEntriesPage({_offset: offset, _limit: pageSize});
            for (uint256 i; i < page.length; i++) {
                assertEq(page[i].account, allEntries[readCount].account, "paged entry account mismatch");
                assertEq(page[i].data, allEntries[readCount].data, "paged entry data mismatch");
                readCount++;
            }
        }

        assertEq(readCount, allEntries.length, "paged entries count mismatch");
    }

    function test_WhenCallingGetEntriesCount() external {
        // It should return the number of registered accounts.
        assertEq(registry.getEntriesCount(), 0, "initial entries count mismatch");

        __seedEntries();
        assertEq(registry.getEntriesCount(), SEEDED_ENTRIES_COUNT, "entries count mismatch after seeding");

        vm.prank(owner);
        registry.removeData(seededAccounts[0]);
        assertEq(registry.getEntriesCount(), SEEDED_ENTRIES_COUNT - 1, "entries count mismatch after removal");
    }

    modifier whenCallingGetData() {
        _;
    }

    function test_GivenTheAccountIsNotRegistered_WhenCallingGetData() external view whenCallingGetData {
        // It should return empty data.
        assertEq(registry.getData(account).length, 0, "data not empty for unregistered account");
    }

    function test_GivenTheAccountIsRegistered_WhenCallingGetData() external whenCallingGetData {
        // It should return the data.
        __setData(account, data);

        assertEq(registry.getData(account), data, "data mismatch");
    }
}
