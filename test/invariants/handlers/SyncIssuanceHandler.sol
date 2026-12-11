// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {SyncDepositHandler} from "src/components/issuance/deposit-handlers/SyncDepositHandler.sol";
import {SyncRedeemHandler} from "src/components/issuance/redeem-handlers/SyncRedeemHandler.sol";
import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title SyncIssuanceHandler
/// @notice Actors deposit through the sync deposit handler and redeem through the sync redeem handler, each settling
/// in the same call
/// @dev Both components run with share price staleness checks disabled and no depositor allowlist (set in `setUp`, no
/// action changes them), so neither refuses an actor for a stale price or a missing listing. Amounts are priced with
/// the same expected amounts as the queues' executions (see `HandlerBase`), so the queues and the sync components are
/// checked against one reference.
contract SyncIssuanceHandler is HandlerBase {
    string internal constant ACTION_SYNC_DEPOSIT = "syncDeposit";
    string internal constant ACTION_SYNC_REDEEM = "syncRedeem";

    /// @dev Largest sync deposit, so actors' balances last for a whole run
    uint256 internal constant MAX_DEPOSIT_ASSETS = 1_000_000e6;

    SyncDepositHandler internal immutable syncDepositHandler;
    SyncRedeemHandler internal immutable syncRedeemHandler;

    constructor(
        InvariantGhosts _ghosts,
        Shares _shares,
        IERC20 _asset,
        SyncDepositHandler _syncDepositHandler,
        SyncRedeemHandler _syncRedeemHandler
    ) HandlerBase(_ghosts, _shares, _asset) {
        syncDepositHandler = _syncDepositHandler;
        syncRedeemHandler = _syncRedeemHandler;

        _registerAction(ACTION_SYNC_DEPOSIT);
        _registerAction(ACTION_SYNC_REDEEM);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice An actor deposits assets it holds and receives its net shares in the same call. Amounts mint at least
    /// one net share: the component refuses a deposit minting none in the same call, so there is no dust to leave
    /// pending as there is with the queue. Any refusal fails the run.
    function syncDeposit(uint256 _actorSeed, uint256 _assets) external {
        _startAction(ACTION_SYNC_DEPOSIT);

        address actor = _actor(_actorSeed);
        uint256 balance = asset.balanceOf(actor);
        uint256 smallestAssets = _smallestDepositMintingShares();
        if (balance < smallestAssets) {
            _skip("asset balance below smallest deposit minting shares");
            return;
        }
        // At a share price high enough to put the smallest deposit above the cap, deposit just the smallest
        uint256 maxAssets = _min(balance, MAX_DEPOSIT_ASSETS);
        if (maxAssets < smallestAssets) maxAssets = smallestAssets;
        _assets = _bound(_assets, smallestAssets, maxAssets);

        uint256 expectedNetShares = _expectedNetSharesForDeposit(_assets);

        vm.recordLogs();
        _prank(actor);
        syncDepositHandler.deposit(_assets);
        _recordFeeSettlements(vm.getRecordedLogs());

        // The deposit should mint its expected net shares and move its assets, as deposited, into Shares
        ghosts.recordMint(expectedNetShares);
        ghosts.recordSharesAssetIn(_assets);
    }

    /// @notice An actor holding shares redeems some of them and is paid out in the same call. Amounts pay out at
    /// least 1 wei: the component refuses a redemption paying nothing. Skipped if the expected payout exceeds Shares'
    /// asset balance, checked before the call, so a legitimate shortfall is not a failure while a payout above the
    /// expected one (Shares then short) still fails the run, as does any other refusal.
    function syncRedeem(uint256 _actorSeed, uint256 _shares) external {
        _startAction(ACTION_SYNC_REDEEM);

        (bool found, address actor) = _findActorWithShares(_actorSeed);
        if (!found) {
            _skip("no actor with shares");
            return;
        }
        uint256 balance = shares.balanceOf(actor);
        uint256 smallestShares = _smallestRedeemPayingAssets();
        if (balance < smallestShares) {
            _skip("share balance below smallest redemption paying assets");
            return;
        }
        _shares = _bound(_shares, smallestShares, balance);

        uint256 expectedPayout = _expectedAssetsForRedeem(_shares);
        if (expectedPayout > asset.balanceOf(address(shares))) {
            _skip("Shares short of assets");
            return;
        }

        vm.recordLogs();
        _prank(actor);
        syncRedeemHandler.redeem(_shares);
        _recordFeeSettlements(vm.getRecordedLogs());

        // The redemption should pay out its expected assets from Shares and burn its gross shares, as redeemed
        ghosts.recordSharesAssetOut(expectedPayout);
        ghosts.recordBurn(_shares);
    }
}
