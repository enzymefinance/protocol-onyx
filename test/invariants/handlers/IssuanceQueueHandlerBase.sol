// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title IssuanceQueueHandlerBase
/// @notice Request bookkeeping shared by the deposit and redeem queue handlers: which ids are pending, how to cancel
/// one, and how to pick an execution batch and total what it should mint or pay out (each request's expected amount
/// comes from the expected amounts in `HandlerBase`)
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
}
