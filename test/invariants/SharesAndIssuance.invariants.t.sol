// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {InvariantTestBase} from "test/invariants/InvariantTestBase.sol";

/// @title SharesAndIssuanceInvariants
/// @notice Shares supply, Shares' asset custody and issuance queue invariants, checked after every handler call
/// @dev `[XXX-n]` in assertion messages are property IDs from test/invariants/Invariants.md. One `invariant_*` per
/// property, each naming its ID in its NatSpec; forge checks them all after every call of one shared campaign.
contract SharesAndIssuanceInvariants is InvariantTestBase {
    //==================================================================================================================
    // Shares supply
    //==================================================================================================================

    /// @notice SUP-1: Shares' total supply equals the sum of the share balances of all tracked holders (actors,
    /// decoys, both queues and the withdrawal sink), so no shares ever sit with an untracked address
    function invariant_totalSupplyEqualsSumOfTrackedBalances() public view {
        address[] memory holders = ghosts.getTrackedHolders();

        uint256 sumOfBalances;
        for (uint256 i; i < holders.length; i++) {
            sumOfBalances += shares.balanceOf(holders[i]);
        }

        assertEq(shares.totalSupply(), sumOfBalances, "[SUP-1] totalSupply != sum of tracked balances");
    }

    /// @notice SUP-2: Shares' total supply equals the initial supply plus every share that should have been minted
    /// minus every share that should have been burned, as the handlers expect them
    function invariant_supplyIsInitialPlusMintedMinusBurned() public view {
        assertEq(
            shares.totalSupply(),
            initialSupply + ghosts.minted() - ghosts.burned(),
            "[SUP-2] totalSupply != initial + minted - burned"
        );
    }

    //==================================================================================================================
    // Shares asset custody
    //==================================================================================================================

    /// @notice AST-1: Shares' asset balance equals every asset that came in from deposit executions and sync deposits,
    /// minus every asset that should have left (expected redeem payouts of executions and sync redemptions, fee claims,
    /// admin and privileged withdrawals), plus the assets donated straight to Shares
    function invariant_sharesAssetBalanceIsInMinusOutPlusDonated() public view {
        assertEq(
            asset.balanceOf(address(shares)),
            ghosts.sharesAssetIn() + ghosts.sharesAssetDonated() - ghosts.sharesAssetOut(),
            "[AST-1] Shares asset balance != in - out + donated"
        );
    }

    //==================================================================================================================
    // Issuance queues
    //==================================================================================================================

    /// @notice QUE-1: The deposit queue's asset balance equals the assets of every pending deposit request plus the
    /// assets donated straight to the queue
    function invariant_depositQueueHoldsPendingPlusDonatedAssets() public view {
        assertEq(
            asset.balanceOf(address(depositQueue)),
            ghosts.pendingAmount(InvariantGhosts.Queue.Deposit) + ghosts.donatedAmount(InvariantGhosts.Queue.Deposit),
            "[QUE-1] deposit queue asset balance != pending + donated"
        );
    }

    /// @notice QUE-2: The redeem queue's share balance equals the shares of every pending redeem request plus the
    /// shares donated straight to the queue
    function invariant_redeemQueueHoldsPendingPlusDonatedShares() public view {
        assertEq(
            shares.balanceOf(address(redeemQueue)),
            ghosts.pendingAmount(InvariantGhosts.Queue.Redeem) + ghosts.donatedAmount(InvariantGhosts.Queue.Redeem),
            "[QUE-2] redeem queue share balance != pending + donated"
        );
    }
}
