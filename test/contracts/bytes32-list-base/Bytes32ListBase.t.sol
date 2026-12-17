// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";

import {Bytes32ListBase} from "src/infra/lists/bytes32-list/Bytes32ListBase.sol";

import {Bytes32ListBaseHarness} from "test/harnesses/Bytes32ListBaseHarness.sol";

contract Bytes32ListBaseTest is Test {
    address authAccount = makeAddr("authAccount");

    bytes32 constant ITEM_A = keccak256("itemA");
    bytes32 constant ITEM_B = keccak256("itemB");

    Bytes32ListBaseHarness list;

    function setUp() public {
        list = new Bytes32ListBaseHarness();
        list.setAuthAccount(authAccount);
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    function __items(bytes32 _item) internal pure returns (bytes32[] memory items_) {
        items_ = new bytes32[](1);
        items_[0] = _item;
    }

    function __items(bytes32 _itemA, bytes32 _itemB) internal pure returns (bytes32[] memory items_) {
        items_ = new bytes32[](2);
        items_[0] = _itemA;
        items_[1] = _itemB;
    }

    function __addToList(bytes32[] memory _items) internal {
        vm.prank(authAccount);
        list.addToList(_items);
    }

    //==================================================================================================================
    // Tests
    //==================================================================================================================

    modifier whenCallingAddToList() {
        _;
    }

    function test_WhenTheCallerIsNotAuth() external whenCallingAddToList {
        // It should revert with {Bytes32List__Unauthorized}.
        address randomUser = makeAddr("randomUser");

        vm.expectRevert({revertData: Bytes32ListBase.Bytes32List__Unauthorized.selector, reverter: address(list)});

        vm.prank(randomUser);
        list.addToList(__items(ITEM_A));
    }

    modifier whenTheCallerIsAuth() {
        _;
    }

    function test_GivenAnItemIsAlreadyInTheList() external whenCallingAddToList whenTheCallerIsAuth {
        // It should revert with {Bytes32List__AddToList__ItemAlreadyInList}.
        __addToList(__items(ITEM_A));

        vm.expectRevert({
            revertData: Bytes32ListBase.Bytes32List__AddToList__ItemAlreadyInList.selector, reverter: address(list)
        });

        vm.prank(authAccount);
        list.addToList(__items(ITEM_B, ITEM_A));
    }

    function test_WhenTheItemsContainADuplicate() external whenCallingAddToList whenTheCallerIsAuth {
        // It should revert with {Bytes32List__AddToList__ItemAlreadyInList}.
        vm.expectRevert({
            revertData: Bytes32ListBase.Bytes32List__AddToList__ItemAlreadyInList.selector, reverter: address(list)
        });

        vm.prank(authAccount);
        list.addToList(__items(ITEM_A, ITEM_A));
    }

    function test_WhenTheItemsAreEmpty() external whenCallingAddToList whenTheCallerIsAuth {
        // It should not emit any event.
        vm.recordLogs();

        vm.prank(authAccount);
        list.addToList(new bytes32[](0));

        assertEq(vm.getRecordedLogs().length, 0, "events emitted for empty items");
    }

    function test_GivenNoItemIsInTheList() external whenCallingAddToList whenTheCallerIsAuth {
        // It should emit an {ItemAdded} event for each item.
        vm.expectEmit(address(list));
        emit Bytes32ListBase.ItemAdded({item: ITEM_A});

        vm.expectEmit(address(list));
        emit Bytes32ListBase.ItemAdded({item: ITEM_B});

        vm.prank(authAccount);
        list.addToList(__items(ITEM_A, ITEM_B));

        // It should add every item to the list.
        assertTrue(list.isInList(ITEM_A), "item A not in list");
        assertTrue(list.isInList(ITEM_B), "item B not in list");
    }

    modifier whenCallingRemoveFromList() {
        _;
    }

    function test_WhenTheCallerIsNotAuth_WhenCallingRemoveFromList() external whenCallingRemoveFromList {
        // It should revert with {Bytes32List__Unauthorized}.
        __addToList(__items(ITEM_A));
        address randomUser = makeAddr("randomUser");

        vm.expectRevert({revertData: Bytes32ListBase.Bytes32List__Unauthorized.selector, reverter: address(list)});

        vm.prank(randomUser);
        list.removeFromList(__items(ITEM_A));
    }

    function test_GivenAnItemIsNotInTheList() external whenCallingRemoveFromList whenTheCallerIsAuth {
        // It should revert with {Bytes32List__RemoveFromList__ItemNotInList}.
        __addToList(__items(ITEM_A));

        vm.expectRevert({
            revertData: Bytes32ListBase.Bytes32List__RemoveFromList__ItemNotInList.selector, reverter: address(list)
        });

        vm.prank(authAccount);
        list.removeFromList(__items(ITEM_A, ITEM_B));
    }

    function test_WhenTheItemsContainADuplicate_WhenTheCallerIsAuth()
        external
        whenCallingRemoveFromList
        whenTheCallerIsAuth
    {
        // It should revert with {Bytes32List__RemoveFromList__ItemNotInList}.
        __addToList(__items(ITEM_A));

        vm.expectRevert({
            revertData: Bytes32ListBase.Bytes32List__RemoveFromList__ItemNotInList.selector, reverter: address(list)
        });

        vm.prank(authAccount);
        list.removeFromList(__items(ITEM_A, ITEM_A));
    }

    function test_WhenTheItemsAreEmpty_WhenTheCallerIsAuth() external whenCallingRemoveFromList whenTheCallerIsAuth {
        // It should not emit any event.
        __addToList(__items(ITEM_A));

        vm.recordLogs();

        vm.prank(authAccount);
        list.removeFromList(new bytes32[](0));

        assertEq(vm.getRecordedLogs().length, 0, "events emitted for empty items");
        assertTrue(list.isInList(ITEM_A), "existing item removed by empty call");
    }

    function test_GivenEveryItemIsInTheList() external whenCallingRemoveFromList whenTheCallerIsAuth {
        __addToList(__items(ITEM_A, ITEM_B));

        // It should emit an {ItemRemoved} event for each item.
        vm.expectEmit(address(list));
        emit Bytes32ListBase.ItemRemoved({item: ITEM_A});

        vm.expectEmit(address(list));
        emit Bytes32ListBase.ItemRemoved({item: ITEM_B});

        vm.prank(authAccount);
        list.removeFromList(__items(ITEM_A, ITEM_B));

        // It should remove every item from the list.
        assertFalse(list.isInList(ITEM_A), "item A still in list");
        assertFalse(list.isInList(ITEM_B), "item B still in list");
    }

    modifier whenCallingIsInList() {
        _;
    }

    function test_GivenTheItemIsNotInTheList() external view whenCallingIsInList {
        // It should return false.
        assertFalse(list.isInList(ITEM_A), "item should not be in list");
    }

    function test_GivenTheItemIsInTheList() external whenCallingIsInList {
        // It should return true.
        __addToList(__items(ITEM_A));

        assertTrue(list.isInList(ITEM_A), "item should be in list");
    }
}
