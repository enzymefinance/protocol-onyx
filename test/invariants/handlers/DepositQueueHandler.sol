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

import {ERC7540LikeDepositQueue} from "src/components/issuance/deposit-handlers/ERC7540LikeDepositQueue.sol";
import {IERC7540LikeDepositHandler} from "src/components/issuance/deposit-handlers/IERC7540LikeDepositHandler.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {IssuanceQueueHandlerBase} from "test/invariants/handlers/IssuanceQueueHandlerBase.sol";

/// @title DepositQueueHandler
/// @notice Drives the life of a deposit request: actors request, cancel and donate, the admin executes batches, and
/// attackers try the invalid moves (mismatched controller/owner, someone else's cancel, early cancel, re-execution)
/// @dev `[XXX-n]` in assertion messages are property IDs from test/invariants/Invariants.md
contract DepositQueueHandler is IssuanceQueueHandlerBase {
    string internal constant ACTION_REQUEST_DEPOSIT = "requestDeposit";
    string internal constant ACTION_CANCEL_DEPOSIT = "cancelDeposit";
    string internal constant ACTION_EXECUTE_DEPOSIT_REQUESTS = "executeDepositRequests";
    string internal constant ACTION_DONATE_ASSET = "donateAssetToDepositQueue";

    string internal constant KIND_EXECUTE_ZERO_SHARE_BATCH = "execute zero-share batch";

    /// @dev Largest deposit request, so actors' balances last for a whole run
    uint256 internal constant MAX_REQUEST_ASSETS = 1_000_000e6;
    /// @dev Largest donation
    uint256 internal constant MAX_DONATION_ASSETS = 10_000e6;

    ERC7540LikeDepositQueue internal immutable depositQueue;
    address internal immutable admin;

    constructor(InvariantGhosts _ghosts, ERC7540LikeDepositQueue _depositQueue, address _admin)
        IssuanceQueueHandlerBase(
            _ghosts, Shares(_depositQueue.share()), IERC20(_depositQueue.asset()), InvariantGhosts.Queue.Deposit
        )
    {
        depositQueue = _depositQueue;
        admin = _admin;

        _registerAction(ACTION_REQUEST_DEPOSIT);
        _registerAction(ACTION_CANCEL_DEPOSIT);
        _registerAction(ACTION_EXECUTE_DEPOSIT_REQUESTS);
        _registerAction(ACTION_DONATE_ASSET);

        _registerSharedQueueKinds({
            _requestAction: ACTION_REQUEST_DEPOSIT,
            _cancelAction: ACTION_CANCEL_DEPOSIT,
            _executeAction: ACTION_EXECUTE_DEPOSIT_REQUESTS
        });
        _registerInvalidAttemptKind(ACTION_EXECUTE_DEPOSIT_REQUESTS, KIND_EXECUTE_ZERO_SHARE_BATCH);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice An actor requests a deposit of assets it holds, as its own controller and owner. Sometimes it first
    /// tries the same request with someone else as owner or controller, which must revert. Amounts are realistic, with
    /// some dust, except in an inflation run (see `_isInflationRun()`), where every request is 1 wei: the attacker's
    /// first deposits leave Shares with only a few wei's worth of shares, so a large donation to Shares followed by a
    /// share value update prices a share above 1e30, and from then on each 1 wei request (pending ones included) mints
    /// 0 shares (REQ-5). A larger deposit executed before then would spoil the inflation.
    function requestDeposit(uint256 _actorSeed, uint256 _assets, uint256 _attackSeed) external {
        _startAction(ACTION_REQUEST_DEPOSIT);

        address actor = _actor(_actorSeed);
        uint256 balance = asset.balanceOf(actor);
        if (balance == 0) {
            _skip("no asset balance");
            return;
        }
        _assets = _isInflationRun(_attackSeed)
            ? 1
            : _boundDustOrRealistic(_assets, _smallestDepositMintingShares(), _min(balance, MAX_REQUEST_ASSETS));

        if (_attackSeed % 4 == 0) __attemptMismatchedRequest(actor, _assets, _attackSeed >> 8);

        _prank(actor);
        uint256 requestId = depositQueue.requestDeposit({_assets: _assets, _controller: actor, _owner: actor});

        assertEq(depositQueue.getDepositRequest(requestId).controller, actor, "[DEP-1] request controller != requester");

        _openRequest({_requestId: requestId, _controller: actor, _amount: _assets});
    }

    /// @notice The controller of a pending request cancels it after `canCancelTime` and gets a full refund. First, the
    /// controller of an already-processed request sometimes tries to cancel it again, someone else sometimes tries to
    /// cancel the seeded request, and the controller of the first request (from the seeded one) whose `canCancelTime`
    /// has not passed tries to cancel it; all must revert.
    function cancelDeposit(uint256 _requestSeed, uint256 _attackSeed) external {
        _startAction(ACTION_CANCEL_DEPOSIT);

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

        uint256 controllerBalanceBefore = asset.balanceOf(request.controller);

        _prank(request.controller);
        uint256 refunded = depositQueue.cancelDeposit(requestId);

        assertEq(refunded, request.amount, "[DEP-2] cancel returned != requested assets");
        assertEq(
            asset.balanceOf(request.controller),
            controllerBalanceBefore + request.amount,
            "[DEP-2] controller not refunded the requested assets"
        );

        _closeCancelled(pendingIndex, requestId);
    }

    /// @notice The admin executes a random, non-empty subset of the pending deposit requests. Sometimes it first tries
    /// the batch with an already-processed id added, and the batch with one of its ids twice; both must revert. If a
    /// request in the batch is expected to mint 0 net shares, the whole batch must revert with `ZeroShares`; the admin
    /// then executes the rest of the batch, or one pending request expected to mint if the batch held only dust.
    /// Without such a request, the batch must execute.
    function executeDepositRequests(uint256 _subsetSeed, uint256 _attackSeed) external {
        _startAction(ACTION_EXECUTE_DEPOSIT_REQUESTS);

        if (pendingIds.length == 0) {
            _skip("no pending requests");
            return;
        }

        RequestBatch memory batch = _pickPendingSubset(_subsetSeed, _expectedNetSharesForDeposit);

        if (processedIds.length > 0 && _attackSeed % 4 == 0) {
            __attemptExecuteWithProcessedId(batch, _attackSeed >> 8);
        }
        (bool attemptDuplicateId, uint256 duplicateIdSeed) = _duplicateIdAttempt(_attackSeed);
        if (attemptDuplicateId) __attemptExecuteWithDuplicateId(batch, duplicateIdSeed);

        bool found;
        (found, batch) = _pickExecutableBatch({
            _subset: batch,
            _seed: _subsetSeed,
            _expectedAmount: _expectedNetSharesForDeposit,
            _attemptExecuteZeroAmountBatch: __attemptExecuteZeroShareBatch,
            _noneExecutableReason: "only zero-share requests pending"
        });
        if (!found) return;

        address[] memory holders = ghosts.getTrackedHolders();
        uint256[] memory sharesBefore = _balancesOf(shares, holders);

        vm.recordLogs();
        _prank(admin);
        depositQueue.executeDepositRequests(batch.requestIds);

        ghosts.recordMint(__checkReportedShares(vm.getRecordedLogs(), batch));
        __checkSharesWentToControllers(batch, holders, sharesBefore);

        // The queue moves each executed request's assets, as requested, into Shares
        uint256 executedAssets;
        for (uint256 i; i < batch.requestIds.length; i++) {
            executedAssets += ghosts.getRequest(queue, batch.requestIds[i]).amount;
        }
        ghosts.recordSharesAssetIn(executedAssets);

        _closeExecuted(batch);
    }

    /// @notice An actor sends assets straight to the deposit queue, outside any request
    function donateAsset(uint256 _actorSeed, uint256 _assets) external {
        _startAction(ACTION_DONATE_ASSET);

        address actor = _actor(_actorSeed);
        uint256 balance = asset.balanceOf(actor);
        if (balance == 0) {
            _skip("no asset balance");
            return;
        }
        _assets = _bound(_assets, 1, _min(balance, MAX_DONATION_ASSETS));

        _prank(actor);
        asset.transfer(address(depositQueue), _assets);

        ghosts.recordDonation(queue, _assets);
    }

    //==================================================================================================================
    // Invalid moves
    //==================================================================================================================

    /// @dev The actor requests with another actor as owner (must revert `OwnerNotSender`) or as controller (must
    /// revert `OwnerNotController`)
    function __attemptMismatchedRequest(address _actor, uint256 _assets, uint256 _seed) private {
        address other = _actorOtherThan(_actor, _seed >> 1);

        if (_seed % 2 == 0) {
            _recordInvalidAttempt(KIND_OWNER_NOT_SENDER);
            _attemptInvalidCall({
                _caller: _actor,
                _target: address(depositQueue),
                _callData: abi.encodeCall(ERC7540LikeDepositQueue.requestDeposit, (_assets, _actor, other)),
                _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__RequestDeposit__OwnerNotSender.selector,
                _attempt: "[REQ-1] request with owner != sender"
            });
        } else {
            _recordInvalidAttempt(KIND_CONTROLLER_NOT_OWNER);
            _attemptInvalidCall({
                _caller: _actor,
                _target: address(depositQueue),
                _callData: abi.encodeCall(ERC7540LikeDepositQueue.requestDeposit, (_assets, other, _actor)),
                _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__RequestDeposit__OwnerNotController.selector,
                _attempt: "[REQ-1] request with controller != owner"
            });
        }
    }

    /// @dev Another actor cancels the request: must revert `Unauthorized`
    function __attemptCancelByNonController(uint256 _requestId, address _controller, uint256 _seed) private {
        _recordInvalidAttempt(KIND_CANCEL_BY_NON_CONTROLLER);
        _attemptInvalidCall({
            _caller: _actorOtherThan(_controller, _seed),
            _target: address(depositQueue),
            _callData: abi.encodeCall(ERC7540LikeDepositQueue.cancelDeposit, (_requestId)),
            _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__CancelRequest__Unauthorized.selector,
            _attempt: "[REQ-2] cancel by non-controller"
        });
    }

    /// @dev The controller of an already executed or cancelled request cancels it again: the queue deleted the
    /// request, so it sees no controller and must revert `Unauthorized`
    function __attemptCancelProcessed(uint256 _seed) private {
        _recordInvalidAttempt(KIND_CANCEL_PROCESSED_ID);

        uint256 requestId = processedIds[_seed % processedIds.length];
        _attemptInvalidCall({
            _caller: ghosts.getRequest(queue, requestId).controller,
            _target: address(depositQueue),
            _callData: abi.encodeCall(ERC7540LikeDepositQueue.cancelDeposit, (requestId)),
            _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__CancelRequest__Unauthorized.selector,
            _attempt: "[REQ-4] cancel of an already-processed id"
        });
    }

    /// @dev The controller cancels before `canCancelTime`: must revert `MinRequestDurationNotElapsed`
    function __attemptEarlyCancel(uint256 _requestId) private {
        _recordInvalidAttempt(KIND_CANCEL_BEFORE_CAN_CANCEL_TIME);
        _attemptInvalidCall({
            _caller: ghosts.getRequest(queue, _requestId).controller,
            _target: address(depositQueue),
            _callData: abi.encodeCall(ERC7540LikeDepositQueue.cancelDeposit, (_requestId)),
            _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__CancelRequest__MinRequestDurationNotElapsed
            .selector,
            _attempt: "[REQ-3] cancel before canCancelTime"
        });
    }

    /// @dev The picked batch without its dust requests, with an already-processed id slotted in: must revert. A
    /// processed id has no assets, so the queue refuses it with `ZeroShares`.
    function __attemptExecuteWithProcessedId(RequestBatch memory _pickedBatch, uint256 _seed) private {
        _recordInvalidAttempt(KIND_EXECUTE_PROCESSED_ID);

        (uint256[] memory batch,) = _batchWithProcessedId(_pickedBatch, _seed);
        _attemptInvalidCall({
            _caller: admin,
            _target: address(depositQueue),
            _callData: abi.encodeCall(ERC7540LikeDepositQueue.executeDepositRequests, (batch)),
            _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__ExecuteDepositRequests__ZeroShares.selector,
            _attempt: "[REQ-4] execute with an already-processed id"
        });
    }

    /// @dev The picked batch without its dust requests, with a copy of one of its ids appended: must revert. The queue
    /// deletes a request as it executes it, so the copy has no assets and the queue refuses it with `ZeroShares`. Not
    /// attempted (nor counted) if the batch held only dust.
    function __attemptExecuteWithDuplicateId(RequestBatch memory _pickedBatch, uint256 _seed) private {
        (bool found, uint256[] memory batch,) = _batchWithDuplicateId(_pickedBatch, _seed);
        if (!found) return;

        _recordInvalidAttempt(KIND_EXECUTE_DUPLICATE_ID);
        _attemptInvalidCall({
            _caller: admin,
            _target: address(depositQueue),
            _callData: abi.encodeCall(ERC7540LikeDepositQueue.executeDepositRequests, (batch)),
            _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__ExecuteDepositRequests__ZeroShares.selector,
            _attempt: "[REQ-4] execute with an id twice in the batch"
        });
    }

    /// @dev A zero-share batch (one holding a request expected to mint 0 net shares): must revert `ZeroShares`
    function __attemptExecuteZeroShareBatch(RequestBatch memory _batch) private {
        _recordInvalidAttempt(KIND_EXECUTE_ZERO_SHARE_BATCH);
        _attemptInvalidCall({
            _caller: admin,
            _target: address(depositQueue),
            _callData: abi.encodeCall(ERC7540LikeDepositQueue.executeDepositRequests, (_batch.requestIds)),
            _expected: ERC7540LikeDepositQueue.ERC7540LikeDepositQueue__ExecuteDepositRequests__ZeroShares.selector,
            _attempt: "[REQ-5] execute of a zero-share batch"
        });
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev The queue reports one `DepositRequestExecuted` per executed id, with the expected net shares. Returns the
    /// total reported minted (what the minted-shares ghost counts).
    function __checkReportedShares(Vm.Log[] memory _logs, RequestBatch memory _batch)
        private
        view
        returns (uint256 mintedShares_)
    {
        uint256 reportedCount;
        // Batch positions already reported, so a repeated id fails even when its amount matches
        bool[] memory reported = new bool[](_batch.requestIds.length);
        for (uint256 i; i < _logs.length; i++) {
            if (
                _logs[i].emitter != address(depositQueue) || _logs[i].topics.length == 0
                    || _logs[i].topics[0] != IERC7540LikeDepositHandler.DepositRequestExecuted.selector
            ) continue;

            (uint256 requestId, uint256 sharesAmount) = abi.decode(_logs[i].data, (uint256, uint256));
            mintedShares_ += sharesAmount;
            reportedCount++;

            (bool inBatch, uint256 index) = _indexOf(_batch.requestIds, requestId);
            assertTrue(inBatch, "[DEP-3] reported execution of an id not in the batch");
            assertFalse(reported[index], "[DEP-3] id reported more than once");
            reported[index] = true;
            assertEq(
                sharesAmount, _batch.expectedAmounts[index], "[DEP-3] reported minted shares != expected net shares"
            );
        }
        assertEq(reportedCount, _batch.requestIds.length, "[DEP-3] executed ids != reported executions");
    }

    /// @dev Each executed request's controller received exactly its expected net shares, and no other tracked
    /// holder received anything
    function __checkSharesWentToControllers(
        RequestBatch memory _batch,
        address[] memory _holders,
        uint256[] memory _sharesBefore
    ) private view {
        uint256[] memory expectedGain = new uint256[](_holders.length);
        for (uint256 i; i < _batch.requestIds.length; i++) {
            assertTrue(
                _addExpectedGain(
                    _holders,
                    expectedGain,
                    ghosts.getRequest(queue, _batch.requestIds[i]).controller,
                    _batch.expectedAmounts[i]
                ),
                "[DEP-4] executed request's controller is not a tracked holder"
            );
        }

        for (uint256 i; i < _holders.length; i++) {
            assertEq(
                shares.balanceOf(_holders[i]),
                _sharesBefore[i] + expectedGain[i],
                "[DEP-4] executed shares did not go to the request's controller"
            );
        }
    }
}
