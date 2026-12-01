// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {FeeHandler} from "src/components/fees/FeeHandler.sol";
import {ValuationHandler} from "src/components/value/ValuationHandler.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title IssuanceQueueHandlerBase
/// @notice Request bookkeeping shared by the deposit and redeem queue handlers: which ids are pending, which are
/// processed, and how to pick a cancellable request, an execution batch, or a batch with a processed id slotted in or
/// one of its ids duplicated
abstract contract IssuanceQueueHandlerBase is HandlerBase {
    /// @dev Requests picked for execution: their ids, their (ascending) positions in `pendingIds` and their expected
    /// amounts (net shares for a deposit, payout for a redemption), all in the same order
    struct RequestBatch {
        uint256[] requestIds;
        uint256[] pendingIndexes;
        uint256[] expectedAmounts;
    }

    /// @dev Invalid-call kinds both queue handlers attempt (each registers them for its own actions)
    string internal constant KIND_OWNER_NOT_SENDER = "owner != sender";
    string internal constant KIND_CONTROLLER_NOT_OWNER = "controller != owner";
    string internal constant KIND_CANCEL_BY_NON_CONTROLLER = "cancel by non-controller";
    string internal constant KIND_CANCEL_PROCESSED_ID = "cancel already-processed id";
    string internal constant KIND_CANCEL_BEFORE_CAN_CANCEL_TIME = "cancel before canCancelTime";
    string internal constant KIND_EXECUTE_PROCESSED_ID = "execute already-processed id";
    string internal constant KIND_EXECUTE_DUPLICATE_ID = "execute duplicate id in batch";

    /// @dev Precision of share amounts, share values, values and asset rates (18 decimals)
    uint256 internal constant PRECISION = 1e18;
    uint256 internal constant ONE_HUNDRED_PERCENT_BPS = 10_000;

    /// @dev The queue this handler drives, the key for every per-queue ghost
    InvariantGhosts.Queue internal immutable queue;

    /// @dev Ids requested but not yet executed or cancelled
    uint256[] internal pendingIds;
    /// @dev Ids executed or cancelled
    uint256[] internal processedIds;

    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset, InvariantGhosts.Queue _queue)
        HandlerBase(_ghosts, _shares, _asset)
    {
        queue = _queue;
    }

    /// @dev Call from the constructor, after registering the actions: registers the invalid-call kinds both queue
    /// handlers attempt for the handler's request, cancel and execute actions
    function _registerSharedQueueKinds(
        string memory _requestAction,
        string memory _cancelAction,
        string memory _executeAction
    ) internal {
        _registerInvalidAttemptKind(_requestAction, KIND_OWNER_NOT_SENDER);
        _registerInvalidAttemptKind(_requestAction, KIND_CONTROLLER_NOT_OWNER);
        _registerInvalidAttemptKind(_cancelAction, KIND_CANCEL_PROCESSED_ID);
        _registerInvalidAttemptKind(_cancelAction, KIND_CANCEL_BY_NON_CONTROLLER);
        _registerInvalidAttemptKind(_cancelAction, KIND_CANCEL_BEFORE_CAN_CANCEL_TIME);
        _registerInvalidAttemptKind(_executeAction, KIND_EXECUTE_PROCESSED_ID);
        _registerInvalidAttemptKind(_executeAction, KIND_EXECUTE_DUPLICATE_ID);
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
            if (block.timestamp >= ghosts.getCanCancelTime(queue, pendingIds[pendingIndex_])) {
                return (true, pendingIndex_);
            }
        }
    }

    /// @dev First pending request, starting at the seeded one, whose `canCancelTime` (fixed at request time) has not
    /// passed yet: the target of an early cancel. Searching every pending request, not only the seeded one, lets the
    /// early cancel run whenever any such request is pending (one made after the admin set a minimum request duration
    /// above 0, within that duration).
    function _findNotYetCancellable(uint256 _seed) internal view returns (bool found_, uint256 requestId_) {
        uint256 pendingCount = pendingIds.length;
        for (uint256 i; i < pendingCount; i++) {
            requestId_ = pendingIds[(_seed % pendingCount + i) % pendingCount];
            if (block.timestamp < ghosts.getCanCancelTime(queue, requestId_)) return (true, requestId_);
        }
    }

    /// @dev Each pending id joins the batch if its seed bit is set; an empty pick falls back to one seeded id. The
    /// batch holds the ids, their (ascending) positions in `pendingIds` and their expected amounts (`_expectedAmount`
    /// of each requested amount).
    function _pickPendingSubset(uint256 _seed, function(uint256) internal view returns (uint256) _expectedAmount)
        internal
        view
        returns (RequestBatch memory batch_)
    {
        uint256 pendingCount = pendingIds.length;
        uint256[] memory indexes = new uint256[](pendingCount);
        uint256 count;
        for (uint256 i; i < pendingCount; i++) {
            if ((_seed >> (i % 256)) & 1 == 1) indexes[count++] = i;
        }
        if (count == 0) indexes[count++] = _seed % pendingCount;

        batch_ = __newBatch(count);
        for (uint256 i; i < count; i++) {
            batch_.pendingIndexes[i] = indexes[i];
            batch_.requestIds[i] = pendingIds[indexes[i]];
            batch_.expectedAmounts[i] = _expectedAmount(ghosts.getRequest(queue, batch_.requestIds[i]).amount);
        }
    }

    /// @dev The batch to execute out of the seeded subset `_subset` (from `_pickPendingSubset()`): the subset itself if
    /// no request in it is expected to round to 0. Otherwise `_attemptExecuteZeroAmountBatch` first tries the whole
    /// subset (and asserts it reverts), then the batch is the subset without those requests or, if they were all it
    /// held, one pending request with a nonzero expected amount. If no pending request has one, the current action
    /// skips with `_noneExecutableReason` and `found_` is false. Dust requests left out stay pending; their controllers
    /// can still cancel them.
    function _pickExecutableBatch(
        RequestBatch memory _subset,
        uint256 _seed,
        function(uint256) internal view returns (uint256) _expectedAmount,
        function(RequestBatch memory) internal _attemptExecuteZeroAmountBatch,
        string memory _noneExecutableReason
    ) internal returns (bool found_, RequestBatch memory batch_) {
        bool removed;
        (batch_, removed) = __withoutZeroAmounts(_subset);
        if (!removed) return (true, _subset);

        _attemptExecuteZeroAmountBatch(_subset);
        if (batch_.requestIds.length > 0) return (true, batch_);

        // The seeded subset held only dust, which piles up in the pending requests: execute one pending request with
        // a nonzero expected amount instead
        batch_ = __pickNonzeroPendingRequest(_seed, _expectedAmount);
        if (batch_.requestIds.length > 0) return (true, batch_);

        _skip(_noneExecutableReason);
    }

    /// @dev The batch without its requests whose expected amount (net shares or payout) is 0, in their original order,
    /// so the pending indexes stay ascending. `removed_` is whether any request was dropped.
    function __withoutZeroAmounts(RequestBatch memory _batch)
        private
        pure
        returns (RequestBatch memory batch_, bool removed_)
    {
        uint256 count;
        for (uint256 i; i < _batch.expectedAmounts.length; i++) {
            if (_batch.expectedAmounts[i] > 0) count++;
        }

        batch_ = __newBatch(count);
        uint256 kept;
        for (uint256 i; i < _batch.expectedAmounts.length; i++) {
            if (_batch.expectedAmounts[i] == 0) continue;
            batch_.requestIds[kept] = _batch.requestIds[i];
            batch_.pendingIndexes[kept] = _batch.pendingIndexes[i];
            batch_.expectedAmounts[kept] = _batch.expectedAmounts[i];
            kept++;
        }
        removed_ = count < _batch.expectedAmounts.length;
    }

    /// @dev A batch of one: the first pending request, starting at the seeded one, whose expected amount
    /// (`_expectedAmount` of its requested amount) is nonzero. Empty if every pending request rounds to 0.
    function __pickNonzeroPendingRequest(
        uint256 _seed,
        function(uint256) internal view returns (uint256) _expectedAmount
    ) private view returns (RequestBatch memory batch_) {
        uint256 pendingCount = pendingIds.length;
        for (uint256 i; i < pendingCount; i++) {
            uint256 pendingIndex = (_seed % pendingCount + i) % pendingCount;
            uint256 expected = _expectedAmount(ghosts.getRequest(queue, pendingIds[pendingIndex]).amount);
            if (expected == 0) continue;

            batch_ = __newBatch(1);
            batch_.requestIds[0] = pendingIds[pendingIndex];
            batch_.pendingIndexes[0] = pendingIndex;
            batch_.expectedAmounts[0] = expected;
            return batch_;
        }
        return __newBatch(0);
    }

    function __newBatch(uint256 _count) private pure returns (RequestBatch memory) {
        return RequestBatch({
            requestIds: new uint256[](_count),
            pendingIndexes: new uint256[](_count),
            expectedAmounts: new uint256[](_count)
        });
    }

    /// @dev The ids of the picked batch `_pickedBatch` (from `_pickPendingSubset()`) without its requests whose
    /// expected amount is 0, with a seeded already-processed id slotted in at a seeded position `slot_`. Leaving the
    /// dust out means only the processed id can make the queue refuse the batch with its zero-amount selector. If the
    /// batch held only dust, the result is just the processed id. Requires at least one processed id.
    function _batchWithProcessedId(RequestBatch memory _pickedBatch, uint256 _seed)
        internal
        view
        returns (uint256[] memory batchIds_, uint256 slot_)
    {
        (RequestBatch memory nonzeroBatch,) = __withoutZeroAmounts(_pickedBatch);
        uint256[] memory nonzeroIds = nonzeroBatch.requestIds;

        uint256 processedId = processedIds[_seed % processedIds.length];
        slot_ = (_seed >> 128) % (nonzeroIds.length + 1);

        batchIds_ = new uint256[](nonzeroIds.length + 1);
        for (uint256 i; i < batchIds_.length; i++) {
            if (i < slot_) batchIds_[i] = nonzeroIds[i];
            else if (i == slot_) batchIds_[i] = processedId;
            else batchIds_[i] = nonzeroIds[i - 1];
        }
    }

    /// @dev Whether an execute call tries the batch with one of its ids twice (in about 1 in 2 calls), and the seed
    /// that picks the duplicated id. Both are read from the attack seed's bits from 64 up, so whether the call tries it
    /// does not follow whether it tries the processed-id batch (decided by the low bits).
    function _duplicateIdAttempt(uint256 _attackSeed) internal pure returns (bool attempt_, uint256 seed_) {
        attempt_ = (_attackSeed >> 64) % 2 == 0;
        seed_ = _attackSeed >> 72;
    }

    /// @dev The ids of the picked batch `_pickedBatch` (from `_pickPendingSubset()`) without its requests whose
    /// expected amount is 0, with a copy of a seeded one of them appended, at `duplicateIndex_` (the last position).
    /// Leaving the dust out means only the copy can make the queue refuse the batch with its zero-amount selector: the
    /// queue deletes a request as it executes it, so it sees the copy as an empty request. `found_` is false if the
    /// batch held only dust.
    function _batchWithDuplicateId(RequestBatch memory _pickedBatch, uint256 _seed)
        internal
        pure
        returns (bool found_, uint256[] memory batchIds_, uint256 duplicateIndex_)
    {
        (RequestBatch memory nonzeroBatch,) = __withoutZeroAmounts(_pickedBatch);
        uint256 nonzeroCount = nonzeroBatch.requestIds.length;
        if (nonzeroCount == 0) return (false, batchIds_, 0);

        duplicateIndex_ = nonzeroCount;

        batchIds_ = new uint256[](nonzeroCount + 1);
        for (uint256 i; i < nonzeroCount; i++) {
            batchIds_[i] = nonzeroBatch.requestIds[i];
        }
        batchIds_[duplicateIndex_] = nonzeroBatch.requestIds[_seed % nonzeroCount];
        found_ = true;
    }

    //==================================================================================================================
    // Closing requests
    //==================================================================================================================

    /// @dev Records a new pending request in the ghosts and in `pendingIds`
    function _openRequest(uint256 _requestId, address _controller, uint256 _amount) internal {
        ghosts.recordRequest({_queue: queue, _requestId: _requestId, _controller: _controller, _amount: _amount});
        pendingIds.push(_requestId);
    }

    /// @dev Records a cancellation and moves the id from `pendingIds` to `processedIds` (swap-and-pop)
    function _closeCancelled(uint256 _pendingIndex, uint256 _requestId) internal {
        ghosts.recordRequestCancelled(queue, _requestId);

        pendingIds[_pendingIndex] = pendingIds[pendingIds.length - 1];
        pendingIds.pop();
        processedIds.push(_requestId);
    }

    /// @dev Records the executions and moves the ids from `pendingIds` to `processedIds`. The pending indexes must
    /// be ascending (as `_pickExecutableBatch()` returns them); they are removed highest first with swap-and-pop.
    function _closeExecuted(RequestBatch memory _batch) internal {
        for (uint256 i; i < _batch.requestIds.length; i++) {
            ghosts.recordRequestExecuted(queue, _batch.requestIds[i]);
            processedIds.push(_batch.requestIds[i]);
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

    // Computed from public getters (share value, asset rate, fee bps) and the request amount, so the amounts the queue
    // reports and moves can be checked against them. Every step rounds down, in the protocol's order, so the expected
    // amounts are exact: no rounding tolerance.

    /// @dev Net shares a deposit of `_assets` mints at the current share price and entrance fee:
    /// gross = assets in value / share price, net = gross - gross * fee bps / 100%
    function _expectedNetSharesForDeposit(uint256 _assets) internal view returns (uint256 netShares_) {
        uint256 grossShares = PRECISION * __assetsToValue(_assets) / __sharePrice();
        netShares_ = grossShares - grossShares * __feeBps({_entrance: true}) / ONE_HUNDRED_PERCENT_BPS;
    }

    /// @dev Assets a redemption of `_grossShares` pays out at the current share price and exit fee:
    /// value of (gross - gross * fee bps / 100%) at the share price, in assets
    function _expectedAssetsForRedeem(uint256 _grossShares) internal view returns (uint256 assets_) {
        uint256 netShares = _grossShares - _grossShares * __feeBps({_entrance: false}) / ONE_HUNDRED_PERCENT_BPS;
        uint256 value = __sharePrice() * netShares / PRECISION;
        assets_ = value * PRECISION * __assetUnit() / (__assetRate() * PRECISION);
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
        uint256 minValue = Math.ceilDiv(__sharePrice(), PRECISION);
        assets_ = Math.ceilDiv(minValue * __assetUnit(), __assetRate());
    }

    /// @dev Smallest redemption (gross shares) that pays out 1 wei of the asset at the current share price and exit
    /// fee, the inverse of `_expectedAssetsForRedeem()`: the payout reaches 1 once the net shares are worth
    /// `ceil(asset rate / asset unit)` in value, and net = gross - floor(gross * fee bps / 100%) reaches that many
    /// shares from the gross amount computed below.
    function _smallestRedeemPayingAssets() internal view returns (uint256 grossShares_) {
        uint256 minValue = Math.ceilDiv(__assetRate(), __assetUnit());
        uint256 minNetShares = Math.ceilDiv(minValue * PRECISION, __sharePrice());
        uint256 keptBps = ONE_HUNDRED_PERCENT_BPS - __feeBps({_entrance: false});
        grossShares_ = (minNetShares - 1) * ONE_HUNDRED_PERCENT_BPS / keptBps + 1;
    }

    //==================================================================================================================
    // Prices and fees
    //==================================================================================================================

    /// @dev The last share value, or 1 value unit per share while none has been set (the protocol's default price)
    function __sharePrice() private view returns (uint256) {
        (uint256 shareValue,) = ValuationHandler(ghosts.valuationHandler()).getShareValue();
        return shareValue > 0 ? shareValue : PRECISION;
    }

    /// @dev Value of `_assets` at the asset's rate (value per whole asset unit, 18 decimals)
    function __assetsToValue(uint256 _assets) private view returns (uint256) {
        return _assets * __assetRate() * PRECISION / (PRECISION * __assetUnit());
    }

    function __assetRate() private view returns (uint256) {
        return ValuationHandler(ghosts.valuationHandler()).getAssetRateInfo(address(asset)).rate;
    }

    function __assetUnit() private view returns (uint256) {
        return 10 ** IERC20Metadata(address(asset)).decimals();
    }

    function __feeBps(bool _entrance) private view returns (uint256) {
        FeeHandler feeHandler = FeeHandler(ghosts.feeHandler());
        if (address(feeHandler) == address(0)) return 0;
        return _entrance ? feeHandler.getEntranceFeeBps() : feeHandler.getExitFeeBps();
    }

    //==================================================================================================================
    // Misc
    //==================================================================================================================

    /// @dev Position of `_requestId` in `_requestIds`
    function _indexOf(uint256[] memory _requestIds, uint256 _requestId)
        internal
        pure
        returns (bool found_, uint256 index_)
    {
        for (uint256 i; i < _requestIds.length; i++) {
            if (_requestIds[i] == _requestId) return (true, i);
        }
    }

    /// @dev Adds `_amount` to the expected gain of `_account` in `_holders`; returns false if it is not a holder
    function _addExpectedGain(
        address[] memory _holders,
        uint256[] memory _expectedGain,
        address _account,
        uint256 _amount
    ) internal pure returns (bool isHolder_) {
        for (uint256 i; i < _holders.length; i++) {
            if (_holders[i] == _account) {
                _expectedGain[i] += _amount;
                return true;
            }
        }
    }
}
