// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {Shares} from "src/shares/Shares.sol";

import {SharesOwnedBytes32ListHarness} from "test/harnesses/SharesOwnedBytes32ListHarness.sol";
import {TestHelpers} from "test/utils/TestHelpers.sol";

contract SharesOwnedBytes32ListTest is TestHelpers {
    Shares shares;
    address owner;
    address admin = makeAddr("admin");

    SharesOwnedBytes32ListHarness list;

    function setUp() public {
        shares = createShares();
        owner = shares.owner();

        vm.prank(owner);
        shares.addAdmin(admin);

        list = new SharesOwnedBytes32ListHarness({_shares: address(shares)});
    }

    modifier whenCallingIsAuth() {
        _;
    }

    function test_WhenTheAccountIsNeitherASharesAdminNorTheSharesOwner() external whenCallingIsAuth {
        // It should return false.
        address randomUser = makeAddr("randomUser");

        assertFalse(list.isAuth(randomUser), "random user should not be auth");
    }

    function test_WhenTheAccountIsTheSharesOwner() external view whenCallingIsAuth {
        // It should return true.
        assertTrue(list.isAuth(owner), "Shares owner should be auth");
    }

    function test_WhenTheAccountIsASharesAdmin() external view whenCallingIsAuth {
        // It should return true.
        assertTrue(list.isAuth(admin), "Shares admin should be auth");
    }
}
