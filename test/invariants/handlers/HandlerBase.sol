// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {FeeHandler} from "src/components/fees/FeeHandler.sol";
import {ValuationHandler} from "src/components/value/ValuationHandler.sol";
import {Shares} from "src/shares/Shares.sol";
import {ONE_HUNDRED_PERCENT_BPS} from "src/utils/Constants.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";

/// @dev The share price the ValuationHandler reports while no share value has been set: 1 value unit per share (18
/// decimals)
uint256 constant DEFAULT_SHARE_PRICE = 1e18;

/// @title HandlerBase
/// @notice Shared helpers for every invariant handler
/// @dev Pattern every action follows (revert policy, `fail_on_revert = true`):
/// 1. `_startAction("<action>")` first: it counts the call and makes it the action later skips are recorded against.
/// 2. Pick inputs with `_bound()` (never `vm.assume()`); when the state offers nothing valid, `_skip("<reason>")`
///    and return early.
/// 3. Happy path: call the protocol directly, no try/catch. Any unexpected revert fails the run.
/// 4. Maths-dependent refusals: wrap in try/catch, skip only for a refusal the action foresees (a selector on its
///    allowlist, via `_skipIfAllowlisted()`, or a shortfall read before the call, e.g. Shares short of assets for a
///    payout) and rethrow everything else. A shortfall the action can compute exactly before the call (e.g. a sync
///    redemption's expected payout against Shares' balance) may instead be skipped before calling, with no
///    try/catch; anything that then reverts fails the run.
/// 5. Record what should have happened in the ghosts, without asserting it: from the call's inputs or from amounts
///    the handler computed before the call (e.g. an execution's minted shares or payouts), not from amounts the
///    protocol reports, so that a contract moving the wrong amount breaks a property. The exception is fees settled,
///    which the handlers do not predict: they are read from the FeeHandler's `*FeeSettled` events.
abstract contract HandlerBase is CommonBase, StdCheats, StdUtils {
    /// @dev About 1 in this many amounts bounded by `_boundDustOrRealistic()` are dust
    uint256 internal constant DUST_ODDS = 4;

    /// @dev Precision of share amounts, share values, values and asset rates (18 decimals)
    uint256 internal constant PRECISION = 1e18;

    /// @dev Largest share amount one privileged mint (`PrivilegedCallHandler`) or one mint handler batch input
    /// (`MintBurnAdminHandler`) asks for: 1M shares
    uint256 internal constant MAX_MINT_SHARES = 1_000_000e18;

    InvariantGhosts internal immutable ghosts;
    Shares internal immutable shares;
    IERC20 internal immutable asset;
    /// @dev Shares' fee handler, fixed for the whole run
    FeeHandler internal immutable feeHandler;
    /// @dev Shares' valuation handler, fixed for the whole run
    ValuationHandler internal immutable valuationHandler;

    /// @dev The action currently running, set by `_startAction()` and read by `_skip()`
    string internal currentAction;

    /// @dev Reads the fee and valuation handlers from `_shares`, so they must be set on it first
    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset) {
        ghosts = _ghosts;
        shares = _shares;
        asset = _asset;
        feeHandler = FeeHandler(_shares.getFeeHandler());
        valuationHandler = ValuationHandler(_shares.getValuationHandler());
    }

    //==================================================================================================================
    // Coverage
    //==================================================================================================================

    /// @dev Call from the constructor for every action the handler exposes
    function _registerAction(string memory _action) internal {
        ghosts.registerAction(_action);
    }

    /// @dev Call first thing in every action: makes `_action` the current action and counts the call
    function _startAction(string memory _action) internal {
        currentAction = _action;
        ghosts.recordCall(_action);
    }

    /// @dev Records that the current action returned early; the caller must `return` right after
    function _skip(string memory _reason) internal {
        ghosts.recordSkip(currentAction, _reason);
    }

    /// @dev Counts a skip if the revert selector is on the allowlist, otherwise rethrows the revert unchanged
    function _skipIfAllowlisted(bytes memory _revertData, bytes4[] memory _allowlist, string memory _reason) internal {
        bytes4 selector = bytes4(_revertData);
        for (uint256 i; i < _allowlist.length; i++) {
            if (selector == _allowlist[i]) {
                _skip(_reason);
                return;
            }
        }

        _rethrow(_revertData);
    }

    /// @dev Whether the revert is a token's `ERC20InsufficientBalance` raised for `_account` (e.g. the payout Shares
    /// cannot cover), as opposed to the same error for another holder
    function _isInsufficientBalanceOf(bytes memory _revertData, address _account) internal pure returns (bool) {
        if (bytes4(_revertData) != IERC20Errors.ERC20InsufficientBalance.selector || _revertData.length < 36) {
            return false;
        }

        address sender;
        assembly {
            sender := mload(add(_revertData, 36))
        }
        return sender == _account;
    }

    /// @dev Reverts with `_revertData` unchanged
    function _rethrow(bytes memory _revertData) internal pure {
        assembly {
            revert(add(_revertData, 32), mload(_revertData))
        }
    }

    //==================================================================================================================
    // Actor selection
    //==================================================================================================================

    function _actorsCount() internal view returns (uint256) {
        return ghosts.getActorsCount();
    }

    /// @dev Any actor, picked by seed
    function _actor(uint256 _seed) internal view returns (address) {
        return ghosts.getActor(_seed % ghosts.getActorsCount());
    }

    /// @dev Number of accounts privileged calls move shares between: actors and decoys
    function _actorsAndDecoysCount() internal view returns (uint256) {
        return _actorsCount() + ghosts.getDecoysCount();
    }

    /// @dev Any actor or decoy, picked by seed (actors first, then decoys)
    function _actorOrDecoy(uint256 _seed) internal view returns (address) {
        uint256 index = _seed % _actorsAndDecoysCount();
        uint256 actorsCount = _actorsCount();
        return index < actorsCount ? ghosts.getActor(index) : ghosts.getDecoy(index - actorsCount);
    }

    /// @dev Any member of the fee recipient pool, picked by seed
    function _feeRecipient(uint256 _seed) internal view returns (address) {
        return ghosts.getFeeRecipient(_seed % ghosts.getFeeRecipientsCount());
    }

    /// @dev First actor, starting at the seeded one, holding any shares (dust included)
    function _findActorWithShares(uint256 _seed) internal view returns (bool found_, address actor_) {
        return _findHolderWithShares(_seed, _actorsCount(), _actor);
    }

    /// @dev First of `_count` candidates (`_candidate(0)` to `_candidate(_count - 1)`), starting at the seeded one and
    /// wrapping around, holding any shares (dust included)
    function _findHolderWithShares(
        uint256 _seed,
        uint256 _count,
        function(uint256) internal view returns (address) _candidate
    ) internal view returns (bool found_, address holder_) {
        for (uint256 i; i < _count; i++) {
            holder_ = _candidate((_seed % _count + i) % _count);
            if (shares.balanceOf(holder_) > 0) return (true, holder_);
        }
    }

    //==================================================================================================================
    // Value maths
    //==================================================================================================================

    // At the live share price and asset rate, read from public getters before the call, so the handlers can tell
    // which amounts round to 0 or exceed a balance. Every step rounds down, in the protocol's order, so the amounts
    // are exact: no rounding tolerance.

    /// @dev The last share value, or `DEFAULT_SHARE_PRICE` while none has been set
    function _sharePrice() internal view returns (uint256) {
        (uint256 shareValue,) = valuationHandler.getShareValue();
        return shareValue > 0 ? shareValue : DEFAULT_SHARE_PRICE;
    }

    /// @dev Value of `_assets` at the asset's rate (value per whole asset unit, 18 decimals)
    function _assetsToValue(uint256 _assets) internal view returns (uint256) {
        return Math.mulDiv(_assets * _assetRate(), PRECISION, PRECISION * _assetUnit());
    }

    /// @dev Assets worth `_value` at the asset's rate (value per whole asset unit, 18 decimals)
    function _valueToAssets(uint256 _value) internal view returns (uint256) {
        return Math.mulDiv(_value * PRECISION, _assetUnit(), _assetRate() * PRECISION);
    }

    /// @dev Smallest value worth at least 1 wei of the asset at its rate, the inverse of `_valueToAssets()`, rounded up
    function _smallestValuePayingAssets() internal view returns (uint256) {
        return Math.ceilDiv(_assetRate(), _assetUnit());
    }

    /// @dev The asset's live rate in the ValuationHandler: value per whole asset unit (18 decimals)
    function _assetRate() internal view returns (uint256) {
        return valuationHandler.getAssetRateInfo(address(asset)).rate;
    }

    /// @dev One whole asset unit in base units (`10 ** decimals`)
    function _assetUnit() internal view returns (uint256) {
        return 10 ** IERC20Metadata(address(asset)).decimals();
    }

    /// @dev The entrance (`_entrance`) or exit fee in bps
    function _feeBps(bool _entrance) internal view returns (uint256) {
        return _entrance ? feeHandler.getEntranceFeeBps() : feeHandler.getExitFeeBps();
    }

    //==================================================================================================================
    // Expected amounts
    //==================================================================================================================

    // Computed with the value maths above (live share price, asset rate and fee bps) from the deposited assets or the
    // redeemed gross shares, before the protocol call. They tell which amounts round to 0, and they are what the
    // ghosts record as minted (deposits) or paid out (redemptions), so what the issuance components report or move is
    // never taken on trust (SUP-2, AST-1). The queues and the sync handlers price alike (the share price from
    // `getSharePrice()`, `calcSharesAmountForValue()` / `calcValueOfSharesAmount()`, the entrance or exit fee settled
    // on the gross shares), so one reference serves both paths. Every step rounds down, in the protocol's order, from
    // the inputs the component reads once per call (a queue once per batch), so the expected amounts are exact: no
    // rounding tolerance. No component mints fee shares: an entrance or exit fee is settled as value owed (fee
    // ledger), and only the net shares are minted.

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

    // The inverses of the expected amounts: the smallest deposited or redeemed amount whose expected amount is nonzero
    // at the current share price and fee. Inverting the expected amounts' round-downs, they round up.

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

    //==================================================================================================================
    // Fee ledger
    //==================================================================================================================

    /// @dev Records in the ghosts every fee the FeeHandler reports settled in `_logs` (management, performance,
    /// entrance and exit `*FeeSettled`, emitted by the FeeHandler only), adding each to what its recipient was
    /// settled; a fee settled to no one is burned, so it is not counted. Call after every action that can settle fees,
    /// with the logs recorded around that action's protocol call.
    function _recordFeeSettlements(Vm.Log[] memory _logs) internal {
        for (uint256 i; i < _logs.length; i++) {
            if (_logs[i].emitter != address(feeHandler) || _logs[i].topics.length == 0) continue;

            bytes32 topic = _logs[i].topics[0];
            if (
                topic != FeeHandler.ManagementFeeSettled.selector && topic != FeeHandler.PerformanceFeeSettled.selector
                    && topic != FeeHandler.EntranceFeeSettled.selector && topic != FeeHandler.ExitFeeSettled.selector
            ) continue;

            (address recipient, uint256 value) = abi.decode(_logs[i].data, (address, uint256));
            if (recipient == address(0)) continue;

            ghosts.recordFeeSettled(recipient, value);
        }
    }

    //==================================================================================================================
    // Pranks
    //==================================================================================================================

    /// @dev Pranks the next external call. Compute every argument (incl. view calls) before calling this.
    function _prank(address _caller) internal {
        vm.prank(_caller);
    }

    //==================================================================================================================
    // Misc
    //==================================================================================================================

    /// @dev Bounds a fuzzed amount to the dust range `[1, _smallestNonDust]` in about 1 in `DUST_ODDS` calls and to
    /// the realistic range `[_smallestNonDust, _max]` in the rest. `_smallestNonDust` is the smallest amount the
    /// protocol does not round to 0 at execution (at the current price), so at that price every dust amount below it
    /// rounds to 0, and `_smallestNonDust` itself to a nonzero result (not always the smallest: at a high share price,
    /// the smallest redemption that pays out pays more than 1 wei). A hash of the fuzzed amount picks the range, so
    /// the fuzzer's bias towards small inputs cannot skew the split. Requires `_max >= 1`.
    function _boundDustOrRealistic(uint256 _amount, uint256 _smallestNonDust, uint256 _max)
        internal
        pure
        returns (uint256)
    {
        bool dust = _oneIn(_amount, DUST_ODDS);
        if (dust || _smallestNonDust >= _max) return _bound(_amount, 1, _min(_smallestNonDust, _max));
        return _bound(_amount, _smallestNonDust, _max);
    }

    /// @dev True in about 1 in `_odds` calls. A hash of `_seed` decides, so the fuzzer's bias towards 0, small and edge
    /// inputs cannot skew the split.
    function _oneIn(uint256 _seed, uint256 _odds) internal pure returns (bool) {
        return uint256(keccak256(abi.encode(_seed))) % _odds == 0;
    }

    /// @dev A value in `[_lowest, _highest]` drawn uniformly by a hash of `_seed` and the range, so the fuzzer's bias
    /// towards 0, small and edge inputs cannot keep it small, and it does not follow `_oneIn()` of the same seed
    function _boundUniform(uint256 _seed, uint256 _lowest, uint256 _highest) internal pure returns (uint256) {
        return _bound(uint256(keccak256(abi.encode(_seed, _lowest, _highest))), _lowest, _highest);
    }

    function _min(uint256 _a, uint256 _b) internal pure returns (uint256) {
        return _a < _b ? _a : _b;
    }
}
