// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ERC7540LikeDepositQueue} from "src/components/issuance/deposit-handlers/ERC7540LikeDepositQueue.sol";
import {ERC7540LikeRedeemQueue} from "src/components/issuance/redeem-handlers/ERC7540LikeRedeemQueue.sol";
import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";

/// @title AdminHandler
/// @notice The vault admin's moves that are not part of a queue's request flow, not fee settings or claims (see
/// `FeeAdminHandler`) and not valuation (see `ValuationAdminHandler`): request durations and moving assets out of
/// Shares
contract AdminHandler is HandlerBase {
    string internal constant ACTION_SET_DEPOSIT_MIN_REQUEST_DURATION = "setDepositMinRequestDuration";
    string internal constant ACTION_SET_REDEEM_MIN_REQUEST_DURATION = "setRedeemMinRequestDuration";
    string internal constant ACTION_WITHDRAW_ASSET_TO = "withdrawAssetTo";

    uint256 internal constant MAX_MIN_REQUEST_DURATION = 30 days;
    /// @dev About 1 in this many minimum request durations set are 0 (the protocol default, which every run also starts
    /// with); the rest are uniform in [1 second, 30 days], short ones (below the 7-day `max_time_delay`) included. A
    /// hash of the fuzzed duration picks both, so the fuzzer's bias towards 0 and small inputs cannot skew the mix:
    /// requests get a spread of `canCancelTime`s, some of them cancellable at once. The cancel actions' completion in
    /// the coverage gate depends on this mix, and the gate's sweeps were measured with it.
    uint256 internal constant ZERO_MIN_REQUEST_DURATION_ODDS = 8;

    ERC7540LikeDepositQueue internal immutable depositQueue;
    ERC7540LikeRedeemQueue internal immutable redeemQueue;
    address internal immutable admin;
    /// @dev Where the admin withdraws Shares' assets to (a tracked holder)
    address internal immutable sink;

    constructor(
        InvariantGhosts _ghosts,
        Shares _shares,
        IERC20 _asset,
        ERC7540LikeDepositQueue _depositQueue,
        ERC7540LikeRedeemQueue _redeemQueue,
        address _admin,
        address _sink
    ) HandlerBase(_ghosts, _shares, _asset) {
        depositQueue = _depositQueue;
        redeemQueue = _redeemQueue;
        admin = _admin;
        sink = _sink;

        _registerAction(ACTION_SET_DEPOSIT_MIN_REQUEST_DURATION);
        _registerAction(ACTION_SET_REDEEM_MIN_REQUEST_DURATION);
        _registerAction(ACTION_WITHDRAW_ASSET_TO);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice The admin sets the deposit minimum request duration in [0, 30 days]. Requests already made
    /// keep the duration fixed when they were made.
    function setDepositMinRequestDuration(uint256 _duration) external {
        _startAction(ACTION_SET_DEPOSIT_MIN_REQUEST_DURATION);

        uint24 duration = __boundMinRequestDuration(_duration);

        _prank(admin);
        depositQueue.setDepositMinRequestDuration(duration);

        ghosts.setMinRequestDuration(InvariantGhosts.Queue.Deposit, duration);
    }

    /// @notice The admin sets the redeem minimum request duration in [0, 30 days]. Requests already made
    /// keep the duration fixed when they were made.
    function setRedeemMinRequestDuration(uint256 _duration) external {
        _startAction(ACTION_SET_REDEEM_MIN_REQUEST_DURATION);

        uint24 duration = __boundMinRequestDuration(_duration);

        _prank(admin);
        redeemQueue.setRedeemMinRequestDuration(duration);

        ghosts.setMinRequestDuration(InvariantGhosts.Queue.Redeem, duration);
    }

    /// @notice The admin withdraws some of Shares' assets to the sink
    function withdrawAssetTo(uint256 _assets) external {
        _startAction(ACTION_WITHDRAW_ASSET_TO);

        uint256 balance = asset.balanceOf(address(shares));
        if (balance == 0) {
            _skip("Shares holds no assets");
            return;
        }
        _assets = _bound(_assets, 1, balance);

        _prank(admin);
        shares.withdrawAssetTo({_asset: address(asset), _to: sink, _amount: _assets});

        ghosts.recordSharesAssetOut(_assets);
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev 0 in about 1 in `ZERO_MIN_REQUEST_DURATION_ODDS` calls, otherwise uniform in [1 second, 30 days]
    function __boundMinRequestDuration(uint256 _duration) private pure returns (uint24) {
        if (_oneIn(_duration, ZERO_MIN_REQUEST_DURATION_ODDS)) return 0;
        return uint24(_boundUniform(_duration, 1, MAX_MIN_REQUEST_DURATION));
    }
}
