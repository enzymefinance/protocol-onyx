// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {ValuationHandler} from "src/components/value/ValuationHandler.sol";
import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title ValuationAdminHandler
/// @notice The vault admin's valuation moves: setting the asset rate (which never expires) and updating the share
/// value from the tracked positions (Shares' assets) plus a fuzzed untracked positions value
contract ValuationAdminHandler is HandlerBase {
    string internal constant ACTION_SET_ASSET_RATE = "setAssetRate";
    string internal constant ACTION_UPDATE_SHARE_VALUE = "updateShareValue";

    /// @dev Lowest asset rate set (value per whole asset unit, 18 decimals): 1 asset unit is worth 0.001 value units
    uint256 internal constant MIN_ASSET_RATE = 1e15;
    /// @dev Decades between the lowest and highest asset rate set (1e15 to 1e21)
    uint256 internal constant ASSET_RATE_DECADES = 6;

    address internal immutable admin;

    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset, address _admin)
        HandlerBase(_ghosts, _shares, _asset)
    {
        admin = _admin;

        _registerAction(ACTION_SET_ASSET_RATE);
        _registerAction(ACTION_UPDATE_SHARE_VALUE);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice The admin sets the asset's rate, log-uniform in [1e15, 1e21] (each decade equally likely, uniform
    /// within it). The rate never expires, like the rate every vault starts with.
    function setAssetRate(uint256 _rateSeed) external {
        _startAction(ACTION_SET_ASSET_RATE);

        uint128 rate = __boundAssetRate(_rateSeed);

        _prank(admin);
        valuationHandler.setAssetRate(
            ValuationHandler.AssetRateInput({asset: address(asset), rate: rate, expiry: type(uint40).max})
        );
    }

    /// @notice The admin updates the share value from the tracked positions (Shares' asset balance at the live rate,
    /// T) plus an untracked positions value U of at least `max(0, F - T)` (F: the fees owed before the call) plus a
    /// uniform extra in [0, T]. Skipped when the resulting share value does not fit in 128 bits (a tiny supply against
    /// a large value).
    /// @dev An update where the fees owed exceed T + U is never a skip here. Before the call it cannot arise: U is
    /// chosen to cover F - T. After the update settles dynamic fees, the fees owed could only overshoot T + U through
    /// the management fee, whose uncapped growth makes the FeeHandler's settlement underflow (a panic, not a named
    /// error); `FeeAdminHandler` keeps the management fee rate at or below 20% a year so that this stays out of reach
    /// (see `MAX_MANAGEMENT_FEE_RATE_BPS`). That uncapped growth is a protocol finding flagged in the PR, so no Panic
    /// is allowlisted: if it is ever reached, the run fails.
    function updateShareValue(uint256 _untrackedValueSeed) external {
        _startAction(ACTION_UPDATE_SHARE_VALUE);

        uint256 trackedValue = _assetsToValue(asset.balanceOf(address(shares)));
        int256 untrackedValueArg = SafeCast.toInt256(__boundUntrackedValue(_untrackedValueSeed, trackedValue));

        vm.recordLogs();
        _prank(admin);
        try valuationHandler.updateShareValue(untrackedValueArg) {
            _recordFeeSettlements(vm.getRecordedLogs());
        } catch (bytes memory revertData) {
            bytes4[] memory allowlist = new bytes4[](1);
            allowlist[0] = SafeCast.SafeCastOverflowedUintDowncast.selector;
            _skipIfAllowlisted({_revertData: revertData, _allowlist: allowlist, _reason: "share value above uint128"});
        }
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev Log-uniform by decade in [1e15, 1e21]: a seeded decade, then uniform within it
    function __boundAssetRate(uint256 _seed) private pure returns (uint128) {
        uint256 low = MIN_ASSET_RATE * 10 ** _boundUniform(_seed, 0, ASSET_RATE_DECADES - 1);
        return uint128(_boundUniform(uint256(keccak256(abi.encode(_seed))), low, low * 10));
    }

    /// @dev At least what nets out the fees owed beyond the tracked value (so the update can succeed), plus a uniform
    /// extra in [0, `_trackedValue`] (at most doubling the tracked value, so the share price stays near what Shares'
    /// assets back and redemptions keep paying out)
    function __boundUntrackedValue(uint256 _seed, uint256 _trackedValue) private view returns (uint256) {
        uint256 feesOwed = feeHandler.getTotalValueOwed();
        uint256 shortfall = feesOwed > _trackedValue ? feesOwed - _trackedValue : 0;
        return shortfall + _boundUniform(_seed, 0, _trackedValue);
    }
}
