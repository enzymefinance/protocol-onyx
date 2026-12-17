// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {OwnableBytes32List} from "src/infra/lists/bytes32-list/OwnableBytes32List.sol";

contract OwnableBytes32ListTest is Test {
    address owner = makeAddr("owner");

    OwnableBytes32List list;

    function setUp() public {
        list = new OwnableBytes32List();
        list.init({_owner: owner});
    }

    modifier whenCallingInit() {
        _;
    }

    function test_GivenTheContractIsAlreadyInitialized() external whenCallingInit {
        // It should revert with {InvalidInitialization}.
        vm.expectRevert({revertData: Initializable.InvalidInitialization.selector, reverter: address(list)});

        list.init({_owner: makeAddr("newOwner")});
    }

    modifier givenTheContractIsNotInitialized() {
        list = new OwnableBytes32List();
        _;
    }

    function test_WhenTheOwnerIsTheZeroAddress() external whenCallingInit givenTheContractIsNotInitialized {
        // It should revert with {OwnableInvalidOwner}.
        vm.expectRevert({
            revertData: abi.encodeWithSelector(OwnableUpgradeable.OwnableInvalidOwner.selector, address(0)),
            reverter: address(list)
        });

        list.init({_owner: address(0)});
    }

    function test_WhenTheOwnerIsNotTheZeroAddress() external whenCallingInit givenTheContractIsNotInitialized {
        // It should set the owner.
        list.init({_owner: owner});

        assertEq(list.owner(), owner, "owner not set");
    }

    modifier whenCallingIsAuth() {
        _;
    }

    function test_WhenTheAccountIsNotTheOwner() external whenCallingIsAuth {
        // It should return false.
        address randomUser = makeAddr("randomUser");

        assertFalse(list.isAuth(randomUser), "non-owner should not be auth");
    }

    function test_WhenTheAccountIsTheOwner() external view whenCallingIsAuth {
        // It should return true.
        assertTrue(list.isAuth(owner), "owner should be auth");
    }
}
