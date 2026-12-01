// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {CommonBase} from "forge-std/Base.sol";
import {StdAssertions} from "forge-std/StdAssertions.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";

/// @title HandlerBase
/// @notice Shared helpers for every invariant handler
/// @dev Pattern every action follows (revert policy, `fail_on_revert = true`):
/// 1. `_startAction("<action>")` first: it counts the call and makes it the action later skips are recorded against.
/// 2. Pick inputs with `_bound()` (never `vm.assume()`); when the state offers nothing valid, `_skip("<reason>")`
///    and return early.
/// 3. Happy path: call the protocol directly, no try/catch. Any unexpected revert fails the run.
/// 4. Maths-dependent refusals: wrap in try/catch and pass the revert data to `_skipIfAllowlisted()`, which counts
///    a skip only for selectors on that action's allowlist and rethrows everything else.
/// 5. Deliberately invalid calls (wrong caller, too early, mismatched controller/owner, already-processed id, an id
///    twice in one batch, a batch with a zero-share or zero-asset request): name each kind with a `KIND_*` constant
///    and register it for every action that can attempt it with `_registerInvalidAttemptKind()` in the constructor.
///    Count with `_recordInvalidAttempt(KIND_...)`, then make them with `_attemptInvalidCall()`, which asserts that the
///    call reverts with the expected error. They are not skips. When another revert is also acceptable (the redeem
///    execute attempts, where Shares may run short of assets first), make the call with `_callAs()` and, unless it
///    reverted that way, assert with `_checkInvalidCallReverted()`; count such an attempt only once it asserted.
///    The coverage gate (`CoverageInvariants`) fails a campaign in which a registered kind is never attempted, so
///    the handler's seeds must reach every kind it registers.
/// 6. Assert single-call postconditions directly.
/// 7. Record what happened in the ghosts.
abstract contract HandlerBase is CommonBase, StdAssertions, StdCheats, StdUtils {
    /// @dev About 1 in this many amounts bounded by `_boundDustOrRealistic()` are dust
    uint256 internal constant DUST_ODDS = 4;
    /// @dev About 1 in this many runs are inflation runs (see `_isInflationRun()`). Fewer is not enough for the coverage
    /// gate: about 1 in 4 inflation runs reaches a zero-share batch (REQ-5) within `depth` calls, and with 1 in 3 the
    /// batch missed whole 64-run default campaigns in 3 of 200 seeds; with 1 in 2, in none of 400. Over 24 seeded
    /// default campaigns, `claimFees` completed in 6.3% of its calls, against 3.5% when every run seeded an inflated
    /// vault, 7.6% with 1 in 3 and 8.8% with no inflation runs.
    uint256 internal constant INFLATION_RUN_ODDS = 2;

    InvariantGhosts internal immutable ghosts;
    Shares internal immutable shares;
    IERC20 internal immutable asset;

    /// @dev The action currently running, set by `_startAction()` and read by `_skip()` and `_recordInvalidAttempt()`
    string internal currentAction;

    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset) {
        ghosts = _ghosts;
        shares = _shares;
        asset = _asset;
    }

    //==================================================================================================================
    // Coverage
    //==================================================================================================================

    /// @dev Call from the constructor for every action the handler exposes
    function _registerAction(string memory _action) internal {
        ghosts.registerAction(_action);
    }

    /// @dev Call from the constructor, after `_registerAction(_action)`, for every invalid-call kind `_action` can
    /// attempt. Pass the same constant that `_recordInvalidAttempt()` records, so the coverage table lists the kind
    /// even when it never runs.
    function _registerInvalidAttemptKind(string memory _action, string memory _kind) internal {
        ghosts.registerInvalidAttemptKind(_action, _kind);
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

    /// @dev Counts a deliberately invalid call made by the current action (shown in the coverage table, not a skip).
    /// `_kind` must be a `KIND_*` constant registered for the current action, or the ghosts revert.
    function _recordInvalidAttempt(string memory _kind) internal {
        ghosts.recordInvalidAttempt(currentAction, _kind);
    }

    /// @dev Makes a deliberately invalid call as `_caller` and asserts that it reverts with `_expected`
    function _attemptInvalidCall(
        address _caller,
        address _target,
        bytes memory _callData,
        bytes4 _expected,
        string memory _attempt
    ) internal {
        (bool success, bytes memory revertData) = _callAs(_caller, _target, _callData);
        _checkInvalidCallReverted({
            _success: success, _revertData: revertData, _expected: _expected, _attempt: _attempt
        });
    }

    /// @dev For the outcome of a deliberately invalid call: asserts that it reverted, and with `_expected` (the
    /// protocol refused it for the expected reason)
    function _checkInvalidCallReverted(
        bool _success,
        bytes memory _revertData,
        bytes4 _expected,
        string memory _attempt
    ) internal pure {
        assertFalse(_success, string.concat(_attempt, " succeeded"));
        assertEq(
            bytes4(_revertData),
            _expected,
            string.concat(_attempt, " reverted with an unexpected error: ", vm.toString(_revertData))
        );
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

    /// @dev Any actor other than `_excluded`, picked by seed (an attacker or victim for a given account)
    function _actorOtherThan(address _excluded, uint256 _seed) internal view returns (address actor_) {
        uint256 actorsCount = _actorsCount();
        actor_ = _actor(_seed);
        if (actor_ == _excluded) actor_ = _actor(_seed % actorsCount + 1);
    }

    /// @dev Any decoy, picked by seed
    function _decoy(uint256 _seed) internal view returns (address) {
        return ghosts.getDecoy(_seed % ghosts.getDecoysCount());
    }

    /// @dev Number of accounts that try privileged calls: actors and decoys
    function _actorsAndDecoysCount() internal view returns (uint256) {
        return _actorsCount() + ghosts.getDecoysCount();
    }

    /// @dev Any actor or decoy, picked by seed (actors first, then decoys)
    function _actorOrDecoy(uint256 _seed) internal view returns (address) {
        uint256 index = _seed % _actorsAndDecoysCount();
        uint256 actorsCount = _actorsCount();
        return index < actorsCount ? ghosts.getActor(index) : ghosts.getDecoy(index - actorsCount);
    }

    /// @dev First actor, starting at the seeded one, holding any shares (dust included)
    function _findActorWithShares(uint256 _seed) internal view returns (bool found_, address actor_) {
        uint256 actorsCount = _actorsCount();
        for (uint256 i; i < actorsCount; i++) {
            actor_ = _actor(_seed % actorsCount + i);
            if (shares.balanceOf(actor_) > 0) return (true, actor_);
        }
    }

    //==================================================================================================================
    // Pranks
    //==================================================================================================================

    /// @dev Pranks the next external call. Compute every argument (incl. view calls) before calling this.
    function _prank(address _caller) internal {
        vm.prank(_caller);
    }

    /// @dev Calls `_target` as `_caller` and returns the outcome instead of reverting, for calls whose expected
    /// outcome (success or a given error) depends on the caller's role
    function _callAs(address _caller, address _target, bytes memory _callData)
        internal
        returns (bool success_, bytes memory returnData_)
    {
        vm.prank(_caller);
        (success_, returnData_) = _target.call(_callData);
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

    /// @dev Whether this run seeds an inflated vault, as an inflation attacker would: deposits of 1 wei and large
    /// donations to Shares, so that a share value update prices a share above 1e30, where 1 wei deposits mint 0 shares
    /// (REQ-5). About 1 in `INFLATION_RUN_ODDS` runs are; the rest keep realistic deposits and donations, so fees
    /// accrue and claims pay out. The first action of the run that asks decides, by its `_seed`, and the ghosts keep
    /// the answer for the rest of the run.
    function _isInflationRun(uint256 _seed) internal returns (bool) {
        if (!ghosts.isInflationRunDecided()) ghosts.decideInflationRun(_oneIn(_seed, INFLATION_RUN_ODDS));
        return ghosts.isInflationRun();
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

    function _balancesOf(IERC20 _token, address[] memory _holders) internal view returns (uint256[] memory balances_) {
        balances_ = new uint256[](_holders.length);
        for (uint256 i; i < _holders.length; i++) {
            balances_[i] = _token.balanceOf(_holders[i]);
        }
    }
}
