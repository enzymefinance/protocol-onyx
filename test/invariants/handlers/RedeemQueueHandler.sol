// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ERC7540LikeRedeemQueue} from "src/components/issuance/redeem-handlers/ERC7540LikeRedeemQueue.sol";
import {IERC7540LikeRedeemHandler} from "src/components/issuance/redeem-handlers/IERC7540LikeRedeemHandler.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {IssuanceQueueHandlerBase} from "test/invariants/handlers/IssuanceQueueHandlerBase.sol";

/// @title RedeemQueueHandler
/// @notice Drives the life of a redeem request: actors request, cancel and donate shares, the admin executes batches,
/// and attackers try the invalid moves (mismatched controller/owner, someone else's cancel, early cancel,
/// re-execution)
/// @dev `[XXX-n]` in assertion messages are property IDs from test/invariants/Invariants.md
contract RedeemQueueHandler is IssuanceQueueHandlerBase {
    string internal constant ACTION_REQUEST_REDEEM = "requestRedeem";
    string internal constant ACTION_CANCEL_REDEEM = "cancelRedeem";
    string internal constant ACTION_EXECUTE_REDEEM_REQUESTS = "executeRedeemRequests";
    string internal constant ACTION_DONATE_SHARES = "donateSharesToRedeemQueue";

    string internal constant KIND_EXECUTE_ZERO_ASSET_BATCH = "execute zero-asset batch";

    /// @dev Largest donation
    uint256 internal constant MAX_DONATION_SHARES = 10_000e18;
    /// @dev An execute with pending requests tries a processed id first in about 1 in this many calls (by seed). Twice
    /// the deposit queue's rate: redeem executions are rarer (they need shares to be requested), and at 1 in 4 the
    /// attempt missed the first 32 runs of 1 of 60 seeded default campaigns.
    uint256 internal constant EXECUTE_PROCESSED_ID_ODDS = 2;

    ERC7540LikeRedeemQueue internal immutable redeemQueue;
    address internal immutable admin;

    constructor(InvariantGhosts _ghosts, ERC7540LikeRedeemQueue _redeemQueue, address _admin)
        IssuanceQueueHandlerBase(
            _ghosts, Shares(_redeemQueue.share()), IERC20(_redeemQueue.asset()), InvariantGhosts.Queue.Redeem
        )
    {
        redeemQueue = _redeemQueue;
        admin = _admin;

        _registerAction(ACTION_REQUEST_REDEEM);
        _registerAction(ACTION_CANCEL_REDEEM);
        _registerAction(ACTION_EXECUTE_REDEEM_REQUESTS);
        _registerAction(ACTION_DONATE_SHARES);

        _registerSharedQueueKinds({
            _requestAction: ACTION_REQUEST_REDEEM,
            _cancelAction: ACTION_CANCEL_REDEEM,
            _executeAction: ACTION_EXECUTE_REDEEM_REQUESTS
        });
        _registerInvalidAttemptKind(ACTION_EXECUTE_REDEEM_REQUESTS, KIND_EXECUTE_ZERO_ASSET_BATCH);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice An actor holding shares requests a redemption of some of them, as its own controller and owner.
    /// Sometimes it first tries the same request with someone else as owner or controller, which must revert.
    function requestRedeem(uint256 _actorSeed, uint256 _shares, uint256 _attackSeed) external {
        _startAction(ACTION_REQUEST_REDEEM);

        (bool found, address actor) = _findActorWithShares(_actorSeed);
        if (!found) {
            _skip("no actor with shares");
            return;
        }
        _shares = _boundDustOrRealistic(_shares, _smallestRedeemPayingAssets(), shares.balanceOf(actor));

        if (_attackSeed % 4 == 0) __attemptMismatchedRequest(actor, _shares, _attackSeed >> 8);

        _prank(actor);
        uint256 requestId = redeemQueue.requestRedeem({_shares: _shares, _controller: actor, _owner: actor});

        assertEq(redeemQueue.getRedeemRequest(requestId).controller, actor, "[RED-1] request controller != requester");

        _openRequest({_requestId: requestId, _controller: actor, _amount: _shares});
    }

    /// @notice The controller of a pending request cancels it after `canCancelTime` and gets all its shares back.
    /// First, the controller of an already-processed request sometimes tries to cancel it again, someone else
    /// sometimes tries to cancel the seeded request, and the controller of the first request (from the seeded one)
    /// whose `canCancelTime` has not passed tries to cancel it; all must revert.
    function cancelRedeem(uint256 _requestSeed, uint256 _attackSeed) external {
        _startAction(ACTION_CANCEL_REDEEM);

        if (processedIds.length > 0 && (_attackSeed >> 128) % 3 == 0) __attemptCancelProcessed(_attackSeed >> 136);

        if (pendingIds.length == 0) {
            _skip("no pending requests");
            return;
        }

        uint256 seededId = pendingIds[_requestSeed % pendingIds.length];
        InvariantGhosts.RequestSnapshot memory seeded = ghosts.getRequest(queue, seededId);

        if (_attackSeed % 3 == 0) __attemptCancelByNonController(seededId, seeded.controller, _attackSeed >> 8);
        (bool tooEarly, uint256 tooEarlyId) = _findNotYetCancellable(_requestSeed);
        if (tooEarly) __attemptEarlyCancel(tooEarlyId);

        (bool found, uint256 pendingIndex) = _findCancellable(_requestSeed);
        if (!found) {
            _skip("no request past canCancelTime");
            return;
        }
        uint256 requestId = pendingIds[pendingIndex];
        InvariantGhosts.RequestSnapshot memory request = ghosts.getRequest(queue, requestId);

        uint256 controllerBalanceBefore = shares.balanceOf(request.controller);

        _prank(request.controller);
        uint256 refunded = redeemQueue.cancelRedeem(requestId);

        assertEq(refunded, request.amount, "[RED-2] cancel returned != requested shares");
        assertEq(
            shares.balanceOf(request.controller),
            controllerBalanceBefore + request.amount,
            "[RED-2] controller not refunded the requested shares"
        );

        _closeCancelled(pendingIndex, requestId);
    }

    /// @notice The admin executes a random, non-empty subset of the pending redeem requests. Sometimes it first tries
    /// the batch with an already-processed id added, and the batch with one of its ids twice; both must revert. If a
    /// request in the batch is expected to pay out 0 assets, the whole batch must revert with `ZeroAssets`; the admin
    /// then executes the rest of the batch, or one pending request expected to pay out if the batch held only dust.
    /// Without such a request, the batch must execute, or revert because Shares is short of assets only if the batch's
    /// expected payouts exceed Shares' asset balance (otherwise the queue paid out more than expected, breaking RED-4).
    function executeRedeemRequests(uint256 _subsetSeed, uint256 _attackSeed) external {
        _startAction(ACTION_EXECUTE_REDEEM_REQUESTS);

        if (pendingIds.length == 0) {
            _skip("no pending requests");
            return;
        }

        RequestBatch memory batch = _pickPendingSubset(_subsetSeed, _expectedAssetsForRedeem);

        if (processedIds.length > 0 && _attackSeed % EXECUTE_PROCESSED_ID_ODDS == 0) {
            __attemptExecuteWithProcessedId(batch, _attackSeed >> 8);
        }
        (bool attemptDuplicateId, uint256 duplicateIdSeed) = _duplicateIdAttempt(_attackSeed);
        if (attemptDuplicateId) __attemptExecuteWithDuplicateId(batch, duplicateIdSeed);

        bool found;
        (found, batch) = _pickExecutableBatch({
            _subset: batch,
            _seed: _subsetSeed,
            _expectedAmount: _expectedAssetsForRedeem,
            _attemptExecuteZeroAmountBatch: __attemptExecuteZeroAssetBatch,
            _noneExecutableReason: "only zero-asset requests pending"
        });
        if (!found) return;

        address[] memory holders = ghosts.getTrackedHolders();
        uint256[] memory assetsBefore = _balancesOf(asset, holders);
        uint256 sharesAssetsBefore = asset.balanceOf(address(shares));

        vm.recordLogs();
        _prank(admin);
        try redeemQueue.executeRedeemRequests(batch.requestIds) {}
        catch (bytes memory revertData) {
            if (__isSharesShortOfAssets(revertData) && __sumOf(batch.expectedAmounts) > sharesAssetsBefore) {
                _skip("Shares short of assets");
                return;
            }
            _rethrow(revertData);
        }

        ghosts.recordSharesAssetOut(__checkReportedAssets(vm.getRecordedLogs(), batch));
        __checkAssetsWentToControllers(batch, holders, assetsBefore, sharesAssetsBefore);

        // The queue burns each request's gross shares, as requested
        uint256 burnedShares;
        for (uint256 i; i < batch.requestIds.length; i++) {
            burnedShares += ghosts.getRequest(queue, batch.requestIds[i]).amount;
        }
        ghosts.recordBurn(burnedShares);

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

    //==================================================================================================================
    // Invalid moves
    //==================================================================================================================

    /// @dev The actor requests with another actor as owner (must revert `OwnerNotSender`) or as controller (must
    /// revert `OwnerNotController`)
    function __attemptMismatchedRequest(address _actor, uint256 _shares, uint256 _seed) private {
        address other = _actorOtherThan(_actor, _seed >> 1);

        if (_seed % 2 == 0) {
            _recordInvalidAttempt(KIND_OWNER_NOT_SENDER);
            _attemptInvalidCall({
                _caller: _actor,
                _target: address(redeemQueue),
                _callData: abi.encodeCall(ERC7540LikeRedeemQueue.requestRedeem, (_shares, _actor, other)),
                _expected: ERC7540LikeRedeemQueue.ERC7540LikeRedeemQueue__RequestRedeem__OwnerNotSender.selector,
                _attempt: "[REQ-1] redeem request with owner != sender"
            });
        } else {
            _recordInvalidAttempt(KIND_CONTROLLER_NOT_OWNER);
            _attemptInvalidCall({
                _caller: _actor,
                _target: address(redeemQueue),
                _callData: abi.encodeCall(ERC7540LikeRedeemQueue.requestRedeem, (_shares, other, _actor)),
                _expected: ERC7540LikeRedeemQueue.ERC7540LikeRedeemQueue__RequestRedeem__OwnerNotController.selector,
                _attempt: "[REQ-1] redeem request with controller != owner"
            });
        }
    }

    /// @dev Another actor cancels the request: must revert `Unauthorized`
    function __attemptCancelByNonController(uint256 _requestId, address _controller, uint256 _seed) private {
        _recordInvalidAttempt(KIND_CANCEL_BY_NON_CONTROLLER);
        _attemptInvalidCall({
            _caller: _actorOtherThan(_controller, _seed),
            _target: address(redeemQueue),
            _callData: abi.encodeCall(ERC7540LikeRedeemQueue.cancelRedeem, (_requestId)),
            _expected: ERC7540LikeRedeemQueue.ERC7540LikeRedeemQueue__CancelRequest__Unauthorized.selector,
            _attempt: "[REQ-2] redeem cancel by non-controller"
        });
    }

    /// @dev The controller of an already executed or cancelled request cancels it again: the queue deleted the
    /// request, so it sees no controller and must revert `Unauthorized`
    function __attemptCancelProcessed(uint256 _seed) private {
        _recordInvalidAttempt(KIND_CANCEL_PROCESSED_ID);

        uint256 requestId = processedIds[_seed % processedIds.length];
        _attemptInvalidCall({
            _caller: ghosts.getRequest(queue, requestId).controller,
            _target: address(redeemQueue),
            _callData: abi.encodeCall(ERC7540LikeRedeemQueue.cancelRedeem, (requestId)),
            _expected: ERC7540LikeRedeemQueue.ERC7540LikeRedeemQueue__CancelRequest__Unauthorized.selector,
            _attempt: "[REQ-4] redeem cancel of an already-processed id"
        });
    }

    /// @dev The controller cancels before `canCancelTime`: must revert `MinRequestDurationNotElapsed`
    function __attemptEarlyCancel(uint256 _requestId) private {
        _recordInvalidAttempt(KIND_CANCEL_BEFORE_CAN_CANCEL_TIME);
        _attemptInvalidCall({
            _caller: ghosts.getRequest(queue, _requestId).controller,
            _target: address(redeemQueue),
            _callData: abi.encodeCall(ERC7540LikeRedeemQueue.cancelRedeem, (_requestId)),
            _expected: ERC7540LikeRedeemQueue.ERC7540LikeRedeemQueue__CancelRequest__MinRequestDurationNotElapsed
                .selector,
            _attempt: "[REQ-3] redeem cancel before canCancelTime"
        });
    }

    /// @dev The picked batch without its dust requests, with an already-processed id slotted in: must revert. A
    /// processed id has no shares, so the queue refuses it with `ZeroAssets`. If Shares runs short of assets on a
    /// request ahead of the processed id, the processed id is retried alone.
    function __attemptExecuteWithProcessedId(RequestBatch memory _pickedBatch, uint256 _seed) private {
        (uint256[] memory batch, uint256 slot) = _batchWithProcessedId(_pickedBatch, _seed);
        __attemptExecuteRefusedWithZeroAssets({
            _batchIds: batch,
            _refusedIndex: slot,
            _kind: KIND_EXECUTE_PROCESSED_ID,
            _attempt: "[REQ-4] redeem execute with an already-processed id"
        });
    }

    /// @dev The picked batch without its dust requests, with a copy of one of its ids appended: must revert. The queue
    /// deletes a request as it executes it, so the copy has no shares and the queue refuses it with `ZeroAssets`. If
    /// Shares runs short of assets on a request ahead of the copy, the id is retried twice alone. Not attempted (nor
    /// counted) if the batch held only dust.
    function __attemptExecuteWithDuplicateId(RequestBatch memory _pickedBatch, uint256 _seed) private {
        (bool found, uint256[] memory batch, uint256 duplicateIndex) = _batchWithDuplicateId(_pickedBatch, _seed);
        if (!found) return;

        __attemptExecuteRefusedWithZeroAssets({
            _batchIds: batch,
            _refusedIndex: duplicateIndex,
            _kind: KIND_EXECUTE_DUPLICATE_ID,
            _attempt: "[REQ-4] redeem execute with an id twice in the batch"
        });
    }

    /// @dev A zero-asset batch (one holding a request expected to pay out 0 assets): must revert `ZeroAssets`. If
    /// Shares runs short of assets on a request ahead of the first zero-asset one, the zero-asset request is retried
    /// alone.
    function __attemptExecuteZeroAssetBatch(RequestBatch memory _batch) private {
        uint256 firstZeroIndex;
        while (_batch.expectedAmounts[firstZeroIndex] > 0) firstZeroIndex++;
        __attemptExecuteRefusedWithZeroAssets({
            _batchIds: _batch.requestIds,
            _refusedIndex: firstZeroIndex,
            _kind: KIND_EXECUTE_ZERO_ASSET_BATCH,
            _attempt: "[REQ-5] redeem execute of a zero-asset batch"
        });
    }

    /// @dev The admin executes `_batchIds`, whose request at `_refusedIndex` the queue must refuse: must revert
    /// `ZeroAssets`. The first attempt keeps the original order. If pending requests come before the refused one,
    /// Shares may run short of assets on one of them first, which reverts before the refused request is reached; the
    /// admin then retries with only the refused id, as many times as the batch holds it up to `_refusedIndex`: once
    /// for a processed or zero-asset id, which must revert `ZeroAssets` (no shortage accepted). A duplicated id is
    /// retried twice: its first copy pays out, so the retry must revert `ZeroAssets` on the second, unless Shares is
    /// short of that payout too. Then nothing is left to check, so the attempt is not counted; otherwise it is counted
    /// as `_kind`.
    function __attemptExecuteRefusedWithZeroAssets(
        uint256[] memory _batchIds,
        uint256 _refusedIndex,
        string memory _kind,
        string memory _attempt
    ) private {
        (bool success, bytes memory revertData) = __executeAsAdmin(_batchIds);
        if (!success && _refusedIndex > 0 && __isSharesShortOfAssets(revertData)) {
            uint256[] memory refusedOnly = __occurrencesUpTo(_batchIds, _refusedIndex);
            // Copies ahead of the refused one belong to a pending request, which pays out its expected assets
            uint256 payoutAhead = (refusedOnly.length - 1)
                * _expectedAssetsForRedeem(ghosts.getRequest(queue, _batchIds[_refusedIndex]).amount);
            uint256 sharesAssets = asset.balanceOf(address(shares));

            (success, revertData) = __executeAsAdmin(refusedOnly);
            if (!success && __isSharesShortOfAssets(revertData) && payoutAhead > sharesAssets) return;
        }

        _recordInvalidAttempt(_kind);
        _checkInvalidCallReverted({
            _success: success,
            _revertData: revertData,
            _expected: ERC7540LikeRedeemQueue.ERC7540LikeRedeemQueue__ExecuteRedeemRequests__ZeroAssets.selector,
            _attempt: _attempt
        });
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev The admin calls `executeRedeemRequests(_requestIds)` on the queue; returns the call's outcome
    function __executeAsAdmin(uint256[] memory _requestIds) private returns (bool success_, bytes memory revertData_) {
        return _callAs(
            admin, address(redeemQueue), abi.encodeCall(ERC7540LikeRedeemQueue.executeRedeemRequests, (_requestIds))
        );
    }

    /// @dev Whether the revert is the asset's `ERC20InsufficientBalance` raised for Shares (the payout Shares cannot
    /// cover), as opposed to the same error for a share balance
    function __isSharesShortOfAssets(bytes memory _revertData) private view returns (bool) {
        return _isInsufficientBalanceOf(_revertData, address(shares));
    }

    /// @dev `_ids[_index]` once for each time it appears in `_ids[0.._index]`
    function __occurrencesUpTo(uint256[] memory _ids, uint256 _index) private pure returns (uint256[] memory ids_) {
        uint256 count;
        for (uint256 i; i <= _index; i++) {
            if (_ids[i] == _ids[_index]) count++;
        }

        ids_ = new uint256[](count);
        for (uint256 i; i < count; i++) {
            ids_[i] = _ids[_index];
        }
    }

    /// @dev Sum of `_amounts`
    function __sumOf(uint256[] memory _amounts) private pure returns (uint256 sum_) {
        for (uint256 i; i < _amounts.length; i++) {
            sum_ += _amounts[i];
        }
    }

    /// @dev The queue reports one `RedeemRequestExecuted` per executed id, with the expected payout. Returns the total
    /// reported paid out (what the ghosts count as Shares asset out).
    function __checkReportedAssets(Vm.Log[] memory _logs, RequestBatch memory _batch)
        private
        view
        returns (uint256 paidOut_)
    {
        uint256 reportedCount;
        // Batch positions already reported, so a repeated id fails even when its amount matches
        bool[] memory reported = new bool[](_batch.requestIds.length);
        for (uint256 i; i < _logs.length; i++) {
            if (
                _logs[i].emitter != address(redeemQueue) || _logs[i].topics.length == 0
                    || _logs[i].topics[0] != IERC7540LikeRedeemHandler.RedeemRequestExecuted.selector
            ) continue;

            (uint256 requestId, uint256 assetAmount) = abi.decode(_logs[i].data, (uint256, uint256));
            paidOut_ += assetAmount;
            reportedCount++;

            (bool inBatch, uint256 index) = _indexOf(_batch.requestIds, requestId);
            assertTrue(inBatch, "[RED-3] reported execution of an id not in the batch");
            assertFalse(reported[index], "[RED-3] id reported more than once");
            reported[index] = true;
            assertEq(assetAmount, _batch.expectedAmounts[index], "[RED-3] reported redeem payout != expected assets");
        }
        assertEq(reportedCount, _batch.requestIds.length, "[RED-3] executed ids != reported executions");
    }

    /// @dev Each executed request's controller received exactly its expected payout, no other tracked holder
    /// received anything, and Shares paid out exactly the expected total
    function __checkAssetsWentToControllers(
        RequestBatch memory _batch,
        address[] memory _holders,
        uint256[] memory _assetsBefore,
        uint256 _sharesAssetsBefore
    ) private view {
        uint256[] memory expectedGain = new uint256[](_holders.length);
        uint256 expectedTotal;
        for (uint256 i; i < _batch.requestIds.length; i++) {
            expectedTotal += _batch.expectedAmounts[i];
            assertTrue(
                _addExpectedGain(
                    _holders,
                    expectedGain,
                    ghosts.getRequest(queue, _batch.requestIds[i]).controller,
                    _batch.expectedAmounts[i]
                ),
                "[RED-4] executed redeem request's controller is not a tracked holder"
            );
        }

        for (uint256 i; i < _holders.length; i++) {
            assertEq(
                asset.balanceOf(_holders[i]),
                _assetsBefore[i] + expectedGain[i],
                "[RED-4] paid-out assets did not go to the request's controller"
            );
        }
        assertEq(
            asset.balanceOf(address(shares)) + expectedTotal,
            _sharesAssetsBefore,
            "[RED-4] Shares paid out other than the expected assets"
        );
    }
}
