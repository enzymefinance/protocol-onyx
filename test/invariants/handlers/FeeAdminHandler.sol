// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {
    ContinuousFlatRateManagementFeeTracker
} from "src/components/fees/management-fee-trackers/ContinuousFlatRateManagementFeeTracker.sol";
import {
    ContinuousFlatRatePerformanceFeeTracker
} from "src/components/fees/performance-fee-trackers/ContinuousFlatRatePerformanceFeeTracker.sol";
import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title FeeAdminHandler
/// @notice The admin's fee moves: the entrance and exit fees (owed to a member of the fee recipient pool or to no one),
/// the management and performance fee recipients (rotated within the pool), both trackers' rates, the performance
/// fee's hurdle rate, and fee claims. The trackers themselves are never swapped or disabled.
contract FeeAdminHandler is HandlerBase {
    string internal constant ACTION_SET_ENTRANCE_FEE = "setEntranceFee";
    string internal constant ACTION_SET_EXIT_FEE = "setExitFee";
    string internal constant ACTION_SET_MANAGEMENT_FEE_RECIPIENT = "setManagementFeeRecipient";
    string internal constant ACTION_SET_PERFORMANCE_FEE_RECIPIENT = "setPerformanceFeeRecipient";
    string internal constant ACTION_SET_MANAGEMENT_FEE_RATE = "setManagementFeeRate";
    string internal constant ACTION_SET_PERFORMANCE_FEE_RATE = "setPerformanceFeeRate";
    string internal constant ACTION_SET_HURDLE_RATE = "setHurdleRate";
    string internal constant ACTION_CLAIM_FEES = "claimFees";

    /// @dev Highest fee, and highest tracker rate, the FeeHandler and the trackers accept (just under 100%)
    uint256 internal constant MAX_FEE_BPS = 9_999;
    /// @dev Highest management fee rate set (20% a year), well below what the tracker accepts. The management fee due
    /// grows linearly with the time since the last settlement, with no cap, and once rate × time reaches 100% it
    /// exceeds the net value: the FeeHandler's dynamic fee settlement then underflows
    /// (`netValue -= managementFeeAmount`) and the share value update panics. The longest gap a campaign can fuzz is
    /// `depth` × `max_time_delay` (200 × 7 days, about 3.8 years, in the ci profile), so at 20% a year the fee due stays
    /// below about 77% of the net value.
    uint256 internal constant MAX_MANAGEMENT_FEE_RATE_BPS = 2_000;

    ContinuousFlatRateManagementFeeTracker internal immutable managementFeeTracker;
    ContinuousFlatRatePerformanceFeeTracker internal immutable performanceFeeTracker;
    address internal immutable admin;

    constructor(
        InvariantGhosts _ghosts,
        Shares _shares,
        IERC20 _asset,
        ContinuousFlatRateManagementFeeTracker _managementFeeTracker,
        ContinuousFlatRatePerformanceFeeTracker _performanceFeeTracker,
        address _admin
    ) HandlerBase(_ghosts, _shares, _asset) {
        managementFeeTracker = _managementFeeTracker;
        performanceFeeTracker = _performanceFeeTracker;
        admin = _admin;

        _registerAction(ACTION_SET_ENTRANCE_FEE);
        _registerAction(ACTION_SET_EXIT_FEE);
        _registerAction(ACTION_SET_MANAGEMENT_FEE_RECIPIENT);
        _registerAction(ACTION_SET_PERFORMANCE_FEE_RECIPIENT);
        _registerAction(ACTION_SET_MANAGEMENT_FEE_RATE);
        _registerAction(ACTION_SET_PERFORMANCE_FEE_RATE);
        _registerAction(ACTION_SET_HURDLE_RATE);
        _registerAction(ACTION_CLAIM_FEES);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice The admin sets the entrance fee in [0, 9 999] bps, owed to a pool member or to no one
    function setEntranceFee(uint256 _feeBps, uint256 _recipientSeed) external {
        _startAction(ACTION_SET_ENTRANCE_FEE);

        __setFee({_setter: feeHandler.setEntranceFee, _feeBps: _feeBps, _recipientSeed: _recipientSeed});
    }

    /// @notice The admin sets the exit fee in [0, 9 999] bps, owed to a pool member or to no one
    function setExitFee(uint256 _feeBps, uint256 _recipientSeed) external {
        _startAction(ACTION_SET_EXIT_FEE);

        __setFee({_setter: feeHandler.setExitFee, _feeBps: _feeBps, _recipientSeed: _recipientSeed});
    }

    /// @notice The admin moves the management fee to another pool member by setting the same tracker again. Fees
    /// already owed stay with the previous recipient.
    function setManagementFeeRecipient(uint256 _recipientSeed) external {
        _startAction(ACTION_SET_MANAGEMENT_FEE_RECIPIENT);

        address tracker = feeHandler.getManagementFeeTracker();
        address recipient = __pickOtherFeeRecipient(feeHandler.getManagementFeeRecipient(), _recipientSeed);

        _prank(admin);
        feeHandler.setManagementFee({_managementFeeTracker: tracker, _recipient: recipient});
    }

    /// @notice The admin moves the performance fee to another pool member by setting the same tracker again. Fees
    /// already owed stay with the previous recipient.
    function setPerformanceFeeRecipient(uint256 _recipientSeed) external {
        _startAction(ACTION_SET_PERFORMANCE_FEE_RECIPIENT);

        address tracker = feeHandler.getPerformanceFeeTracker();
        address recipient = __pickOtherFeeRecipient(feeHandler.getPerformanceFeeRecipient(), _recipientSeed);

        _prank(admin);
        feeHandler.setPerformanceFee({_performanceFeeTracker: tracker, _recipient: recipient});
    }

    /// @notice The admin sets the management fee rate in [0, 2 000] bps a year (see `MAX_MANAGEMENT_FEE_RATE_BPS`); the
    /// new rate applies to the whole time since the last settlement
    function setManagementFeeRate(uint256 _rate) external {
        _startAction(ACTION_SET_MANAGEMENT_FEE_RATE);

        __setTrackerRate({_setRate: managementFeeTracker.setRate, _rate: _rate, _maxRate: MAX_MANAGEMENT_FEE_RATE_BPS});
    }

    /// @notice The admin sets the performance fee rate in [0, 9 999] bps of the gain above the hurdle-adjusted
    /// high-water mark
    function setPerformanceFeeRate(uint256 _rate) external {
        _startAction(ACTION_SET_PERFORMANCE_FEE_RATE);

        __setTrackerRate({_setRate: performanceFeeTracker.setRate, _rate: _rate, _maxRate: MAX_FEE_BPS});
    }

    /// @notice The admin sets the performance fee's hurdle rate in [0, 9 999] bps a year (the tracker takes any
    /// non-negative rate, but above that the performance fee would rarely settle)
    function setHurdleRate(uint256 _hurdleRate) external {
        _startAction(ACTION_SET_HURDLE_RATE);

        int16 hurdleRate = int16(uint16(_bound(_hurdleRate, 0, MAX_FEE_BPS)));

        _prank(admin);
        performanceFeeTracker.setHurdleRate(hurdleRate);
    }

    /// @notice The admin claims up to the fees owed to a pool member owed enough to pay out at least 1 wei of the
    /// asset, paid in the asset out of Shares at the live rate. Records the claimed value against the pool member and
    /// the assets the claim should pay out of Shares (the value at the live rate, computed before the call, not what
    /// `claimFees` reports). Skipped when no pool member is owed that much, or when Shares holds fewer assets than the
    /// claim pays.
    function claimFees(uint256 _recipientSeed, uint256 _value) external {
        _startAction(ACTION_CLAIM_FEES);

        uint256 minValue = _smallestValuePayingAssets();
        (bool found, address recipient) = __findFeeRecipientOwed(_recipientSeed, minValue);
        if (!found) {
            _skip("nothing payable owed");
            return;
        }
        _value = _bound(_value, minValue, feeHandler.getValueOwedToUser(recipient));

        uint256 expectedAssets = _valueToAssets(_value);

        uint256 sharesAssetsBefore = asset.balanceOf(address(shares));

        _prank(admin);
        try feeHandler.claimFees({_onBehalf: recipient, _value: _value}) {}
        catch (bytes memory revertData) {
            if (_isInsufficientBalanceOf(revertData, address(shares)) && expectedAssets > sharesAssetsBefore) {
                _skip("Shares short of assets");
                return;
            }
            _rethrow(revertData);
        }

        ghosts.recordSharesAssetOut(expectedAssets);
        ghosts.recordFeeClaim(recipient, _value);
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev The body of `setEntranceFee` and `setExitFee`, given the FeeHandler's setter: the admin sets a fee in
    /// [0, 9 999] bps owed to a pool member or to no one
    function __setFee(function(uint16, address) external _setter, uint256 _feeBps, uint256 _recipientSeed) private {
        uint16 feeBps = uint16(_bound(_feeBps, 0, MAX_FEE_BPS));
        address recipient = __pickFeeRecipient(_recipientSeed);

        _prank(admin);
        _setter(feeBps, recipient);
    }

    /// @dev The body of `setManagementFeeRate` and `setPerformanceFeeRate`, given the tracker's `setRate`: the admin
    /// sets a rate in [0, `_maxRate`] bps
    function __setTrackerRate(function(uint16) external _setRate, uint256 _rate, uint256 _maxRate) private {
        uint16 rate = uint16(_bound(_rate, 0, _maxRate));

        _prank(admin);
        _setRate(rate);
    }

    /// @dev A pool member in about 1 in 2 calls, otherwise no one (the fee is then not owed to anyone)
    function __pickFeeRecipient(uint256 _seed) private view returns (address) {
        return _seed % 2 == 0 ? _feeRecipient(_seed >> 1) : address(0);
    }

    /// @dev A pool member other than `_current`, picked by seed
    function __pickOtherFeeRecipient(address _current, uint256 _seed) private view returns (address recipient_) {
        recipient_ = _feeRecipient(_seed);
        if (recipient_ == _current) recipient_ = _feeRecipient(_seed % ghosts.getFeeRecipientsCount() + 1);
    }

    /// @dev First pool member, starting at the seeded one, owed at least `_minValue`
    function __findFeeRecipientOwed(uint256 _seed, uint256 _minValue)
        private
        view
        returns (bool found_, address recipient_)
    {
        uint256 recipientsCount = ghosts.getFeeRecipientsCount();
        for (uint256 i; i < recipientsCount; i++) {
            recipient_ = _feeRecipient(_seed % recipientsCount + i);
            if (feeHandler.getValueOwedToUser(recipient_) >= _minValue) return (true, recipient_);
        }
    }
}
