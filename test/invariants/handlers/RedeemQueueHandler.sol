// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ERC7540LikeRedeemQueue} from "src/components/issuance/redeem-handlers/ERC7540LikeRedeemQueue.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {IssuanceQueueHandlerBase} from "test/invariants/handlers/IssuanceQueueHandlerBase.sol";

/// @title RedeemQueueHandler
/// @notice Drives the life of a redeem request: actors request, cancel and donate shares, and the admin executes
/// batches
contract RedeemQueueHandler is IssuanceQueueHandlerBase {
    string internal constant ACTION_REQUEST_REDEEM = "requestRedeem";
    string internal constant ACTION_CANCEL_REDEEM = "cancelRedeem";
    string internal constant ACTION_EXECUTE_REDEEM_REQUESTS = "executeRedeemRequests";
    string internal constant ACTION_DONATE_SHARES = "donateSharesToRedeemQueue";

    /// @dev Largest donation
    uint256 internal constant MAX_DONATION_SHARES = 10_000e18;

    ERC7540LikeRedeemQueue internal immutable redeemQueue;

    constructor(InvariantGhosts _ghosts, ERC7540LikeRedeemQueue _redeemQueue, address _admin)
        IssuanceQueueHandlerBase(
            _ghosts, Shares(_redeemQueue.share()), IERC20(_redeemQueue.asset()), InvariantGhosts.Queue.Redeem, _admin
        )
    {
        redeemQueue = _redeemQueue;

        _registerAction(ACTION_REQUEST_REDEEM);
        _registerAction(ACTION_CANCEL_REDEEM);
        _registerAction(ACTION_EXECUTE_REDEEM_REQUESTS);
        _registerAction(ACTION_DONATE_SHARES);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice An actor holding shares requests a redemption of some of them, as its own controller and owner
    function requestRedeem(uint256 _actorSeed, uint256 _shares) external {
        _startAction(ACTION_REQUEST_REDEEM);

        (bool found, address actor) = _findActorWithShares(_actorSeed);
        if (!found) {
            _skip("no actor with shares");
            return;
        }
        _shares = _boundDustOrRealistic(_shares, _smallestRedeemPayingAssets(), shares.balanceOf(actor));

        _prank(actor);
        uint256 requestId = redeemQueue.requestRedeem({_shares: _shares, _controller: actor, _owner: actor});

        _openRequest({_requestId: requestId, _controller: actor, _amount: _shares});
    }

    /// @notice The controller of a pending request cancels it after `canCancelTime`
    function cancelRedeem(uint256 _requestSeed) external {
        _startAction(ACTION_CANCEL_REDEEM);
        _cancelRequest(_requestSeed, redeemQueue.cancelRedeem);
    }

    /// @notice The admin executes a random subset of the pending redeem requests, without those expected to pay out 0
    /// assets (see `_pickExecutableSubset()`). Skipped if Shares is short of assets for a payout, but only when the
    /// batch's expected payouts exceed Shares' asset balance: otherwise the queue paid out more than expected, which
    /// fails the run. Any other refusal fails the run.
    function executeRedeemRequests(uint256 _subsetSeed) external {
        _startAction(ACTION_EXECUTE_REDEEM_REQUESTS);

        if (pendingIds.length == 0) {
            _skip("no pending requests");
            return;
        }

        RequestBatch memory batch = _pickExecutableSubset(_subsetSeed, _expectedAssetsForRedeem);
        if (batch.requestIds.length == 0) {
            _skip("picked only zero-asset requests");
            return;
        }

        uint256 expectedPayouts = _expectedTotal(batch);
        uint256 sharesAssetsBefore = asset.balanceOf(address(shares));

        vm.recordLogs();
        _prank(admin);
        try redeemQueue.executeRedeemRequests(batch.requestIds) {}
        catch (bytes memory revertData) {
            if (_isInsufficientBalanceOf(revertData, address(shares)) && expectedPayouts > sharesAssetsBefore) {
                _skip("Shares short of assets");
                return;
            }
            _rethrow(revertData);
        }
        _recordFeeSettlements(vm.getRecordedLogs());

        // Each executed request should pay out its expected assets from Shares and burn its gross shares, as requested
        ghosts.recordSharesAssetOut(expectedPayouts);
        ghosts.recordBurn(_requestedTotal(batch));

        _closeExecuted(batch);
    }

    /// @notice An actor sends shares straight to the redeem queue, outside any request
    function donateShares(uint256 _actorSeed, uint256 _shares) external {
        _startAction(ACTION_DONATE_SHARES);

        (bool found, address actor) = _findActorWithShares(_actorSeed);
        if (!found) {
            _skip("no actor with shares");
            return;
        }
        _shares = _bound(_shares, 1, _min(shares.balanceOf(actor), MAX_DONATION_SHARES));

        _prank(actor);
        shares.transfer(address(redeemQueue), _shares);

        ghosts.recordDonation(queue, _shares);
    }
}
