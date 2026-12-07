// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {Shares} from "src/shares/Shares.sol";
import {ONE_HUNDRED_PERCENT_BPS} from "src/utils/Constants.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title IssuanceQueueHandlerBase
/// @notice Request bookkeeping shared by the deposit and redeem queue handlers: which ids are pending, how to cancel
/// one, and how to pick an execution batch and compute what it should mint or pay out
abstract contract IssuanceQueueHandlerBase is HandlerBase {
    /// @dev Requests picked for execution: their ids, their (ascending) positions in `pendingIds` and their expected
    /// amounts (net shares for a deposit, payout for a redemption), all in the same order
    struct RequestBatch {
        uint256[] requestIds;
        uint256[] pendingIndexes;
        uint256[] expectedAmounts;
    }

    /// @dev The queue this handler drives, the key for every per-queue ghost
    InvariantGhosts.Queue internal immutable queue;
    /// @dev Who executes batches
    address internal immutable admin;

    /// @dev Ids requested but not yet executed or cancelled
    uint256[] internal pendingIds;

    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset, InvariantGhosts.Queue _queue, address _admin)
        HandlerBase(_ghosts, _shares, _asset)
    {
        queue = _queue;
        admin = _admin;
    }

    //==================================================================================================================
    // Picking requests
    //==================================================================================================================

    /// @dev First pending request, starting at the seeded one, whose `canCancelTime` (fixed at request time) has
    /// passed
    function _findCancellable(uint256 _seed) internal view returns (bool found_, uint256 pendingIndex_) {
        uint256 pendingCount = pendingIds.length;
        for (uint256 i; i < pendingCount; i++) {
            pendingIndex_ = (_seed % pendingCount + i) % pendingCount;
            if (block.timestamp >= ghosts.getRequest(queue, pendingIds[pendingIndex_]).canCancelTime) {
                return (true, pendingIndex_);
            }
        }
    }

    /// @dev The batch to execute: each pending id is picked if its seed bit is set (an empty pick falls back to one
    /// seeded id), then the picked requests expected to round to 0 (`_expectedAmount` of the requested amount) are
    /// left out, since the queue refuses a batch holding one. They stay pending; their controllers can still cancel
    /// them. The batch holds the ids, their (ascending) positions in `pendingIds` and their nonzero expected amounts;
    /// it is empty if every picked request rounds to 0.
    function _pickExecutableSubset(uint256 _seed, function(uint256) internal view returns (uint256) _expectedAmount)
        internal
        view
        returns (RequestBatch memory batch_)
    {
        uint256 pendingCount = pendingIds.length;
        uint256[] memory picked = new uint256[](pendingCount);
        uint256 pickedCount;
        for (uint256 i; i < pendingCount; i++) {
            if ((_seed >> (i % 256)) & 1 == 1) picked[pickedCount++] = i;
        }
        if (pickedCount == 0) picked[pickedCount++] = _seed % pendingCount;

        uint256[] memory expected = new uint256[](pickedCount);
        uint256 count;
        for (uint256 i; i < pickedCount; i++) {
            expected[i] = _expectedAmount(ghosts.getRequest(queue, pendingIds[picked[i]]).amount);
            if (expected[i] > 0) count++;
        }

        batch_ = RequestBatch({
            requestIds: new uint256[](count),
            pendingIndexes: new uint256[](count),
            expectedAmounts: new uint256[](count)
        });
        uint256 kept;
        for (uint256 i; i < pickedCount; i++) {
            if (expected[i] == 0) continue;
            batch_.pendingIndexes[kept] = picked[i];
            batch_.requestIds[kept] = pendingIds[picked[i]];
            batch_.expectedAmounts[kept] = expected[i];
            kept++;
        }
    }

    /// @dev Total amount the batch's requests asked for (assets for deposits, gross shares for redemptions), which
    /// the queue moves as requested
    function _requestedTotal(RequestBatch memory _batch) internal view returns (uint256 total_) {
        for (uint256 i; i < _batch.requestIds.length; i++) {
            total_ += ghosts.getRequest(queue, _batch.requestIds[i]).amount;
        }
    }

    /// @dev Total expected amount of the batch (net shares minted for deposits, assets paid out for redemptions)
    function _expectedTotal(RequestBatch memory _batch) internal pure returns (uint256 total_) {
        for (uint256 i; i < _batch.expectedAmounts.length; i++) {
            total_ += _batch.expectedAmounts[i];
        }
    }

    //==================================================================================================================
    // Opening, cancelling and closing requests
    //==================================================================================================================

    /// @dev Records a new pending request in the ghosts and in `pendingIds`
    function _openRequest(uint256 _requestId, address _controller, uint256 _amount) internal {
        ghosts.recordRequest({_queue: queue, _requestId: _requestId, _controller: _controller, _amount: _amount});
        pendingIds.push(_requestId);
    }

    /// @dev The cancel action of both queues, called right after `_startAction()`: the controller of the first
    /// pending request past its `canCancelTime`, from the seeded one, cancels it with `_cancel` (the queue's
    /// `cancelDeposit` or `cancelRedeem`); the request is closed and its id removed from `pendingIds` (swap-and-pop)
    function _cancelRequest(uint256 _requestSeed, function(uint256) external returns (uint256) _cancel) internal {
        if (pendingIds.length == 0) {
            _skip("no pending requests");
            return;
        }

        (bool found, uint256 pendingIndex) = _findCancellable(_requestSeed);
        if (!found) {
            _skip("no request past canCancelTime");
            return;
        }
        uint256 requestId = pendingIds[pendingIndex];

        _prank(ghosts.getRequest(queue, requestId).controller);
        _cancel(requestId);

        ghosts.recordRequestClosed(queue, requestId);
        pendingIds[pendingIndex] = pendingIds[pendingIds.length - 1];
        pendingIds.pop();
    }

    /// @dev Closes the executed requests and removes their ids from `pendingIds`. The pending indexes must be
    /// ascending (as `_pickExecutableSubset()` returns them); they are removed highest first with swap-and-pop.
    function _closeExecuted(RequestBatch memory _batch) internal {
        for (uint256 i; i < _batch.requestIds.length; i++) {
            ghosts.recordRequestClosed(queue, _batch.requestIds[i]);
        }

        for (uint256 i = _batch.pendingIndexes.length; i > 0; i--) {
            uint256 index = _batch.pendingIndexes[i - 1];
            pendingIds[index] = pendingIds[pendingIds.length - 1];
            pendingIds.pop();
        }
    }

    //==================================================================================================================
    // Expected amounts
    //==================================================================================================================

    // Computed with the shared value maths (live share price, asset rate and fee bps, see `HandlerBase`) from the
    // request amount, before the execute call. They tell which requests round to 0 at execution, and they are what the
    // ghosts record as minted (deposits) or paid out (redemptions), so what the queue reports or moves is never taken
    // on trust (SUP-2, AST-1). Every step rounds down, in the protocol's order, from the inputs the queue reads once
    // per batch, so the expected amounts are exact: no rounding tolerance. The queue mints no fee shares: an entrance
    // or exit fee is settled as value owed (fee ledger), and only the net shares are minted.

    /// @dev Net shares a deposit of `_assets` mints at the current share price and entrance fee:
    /// gross = assets in value / share price, net = gross - gross * fee bps / 100%
    function _expectedNetSharesForDeposit(uint256 _assets) internal view returns (uint256 netShares_) {
        uint256 grossShares = PRECISION * _assetsToValue(_assets) / _sharePrice();
        netShares_ = grossShares - grossShares * _feeBps({_entrance: true}) / ONE_HUNDRED_PERCENT_BPS;
    }

    /// @dev Assets a redemption of `_grossShares` pays out at the current share price and exit fee:
    /// value of (gross - gross * fee bps / 100%) at the share price, in assets
    function _expectedAssetsForRedeem(uint256 _grossShares) internal view returns (uint256 assets_) {
        uint256 netShares = _grossShares - _grossShares * _feeBps({_entrance: false}) / ONE_HUNDRED_PERCENT_BPS;
        assets_ = _valueToAssets(_sharePrice() * netShares / PRECISION);
    }

    //==================================================================================================================
    // Dust thresholds
    //==================================================================================================================

    // The inverses of the expected amounts: the smallest requested amount whose expected amount is nonzero at the
    // current share price and fee. Inverting the expected amounts' round-downs, they round up.

    /// @dev Smallest deposit that mints a net share at the current share price, the inverse of
    /// `_expectedNetSharesForDeposit()`: gross shares reach 1 once the assets are worth `ceil(share price / 1e18)` in
    /// value. The entrance fee (below 100%) rounds down to 0 on 1 gross share, so it never takes the last one.
    function _smallestDepositMintingShares() internal view returns (uint256 assets_) {
        uint256 minValue = Math.ceilDiv(_sharePrice(), PRECISION);
        assets_ = Math.ceilDiv(minValue * _assetUnit(), _assetRate());
    }

    /// @dev Smallest redemption (gross shares) that pays out 1 wei of the asset at the current share price and exit
    /// fee, the inverse of `_expectedAssetsForRedeem()`: the payout reaches 1 once the net shares are worth
    /// `ceil(asset rate / asset unit)` in value, and net = gross - floor(gross * fee bps / 100%) reaches that many
    /// shares from the gross amount computed below.
    function _smallestRedeemPayingAssets() internal view returns (uint256 grossShares_) {
        uint256 minNetShares = Math.ceilDiv(_smallestValuePayingAssets() * PRECISION, _sharePrice());
        uint256 keptBps = ONE_HUNDRED_PERCENT_BPS - _feeBps({_entrance: false});
        grossShares_ = (minNetShares - 1) * ONE_HUNDRED_PERCENT_BPS / keptBps + 1;
    }
}
