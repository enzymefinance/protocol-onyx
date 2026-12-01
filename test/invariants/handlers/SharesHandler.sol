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

/// @title SharesHandler
/// @notice Moves shares between actors with `transfer`, `approve` and `transferFrom`, and lets actors donate the
/// asset straight to Shares
/// @dev Recipients are actors only: shares sent to a queue are donations, which get their own actions and ghosts
contract SharesHandler is HandlerBase {
    string internal constant ACTION_TRANSFER = "transfer";
    string internal constant ACTION_TRANSFER_FROM = "transferFrom";
    string internal constant ACTION_APPROVE = "approve";
    string internal constant ACTION_DONATE_ASSET = "donateAssetToShares";

    /// @dev Largest asset donation
    uint256 internal constant MAX_DONATION_ASSETS = 10_000e6;
    /// @dev Largest asset donation in an inflation run (see `_isInflationRun()`): large enough (1e14 wei, a tenth of an
    /// actor's initial balance) for one donation to lift the share price of a vault seeded with a few wei of deposits
    /// above 1e30, where small deposits mint 0 shares (REQ-5). That needs more wei donated than base units of shares
    /// exist, i.e. over 1e12 wei per wei deposited at the default price.
    uint256 internal constant MAX_INFLATION_RUN_DONATION_ASSETS = 100_000_000e6;

    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset) HandlerBase(_ghosts, _shares, _asset) {
        _registerAction(ACTION_TRANSFER);
        _registerAction(ACTION_TRANSFER_FROM);
        _registerAction(ACTION_APPROVE);
        _registerAction(ACTION_DONATE_ASSET);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice An actor holding shares transfers some of them to an actor
    function transfer(uint256 _fromSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_TRANSFER);

        (bool found, address from) = _findActorWithShares(_fromSeed);
        if (!found) {
            _skip("no actor with shares");
            return;
        }
        address to = _actor(_toSeed);
        _amount = _bound(_amount, 1, shares.balanceOf(from));

        _prank(from);
        shares.transfer(to, _amount);
    }

    /// @notice An actor approves another actor to spend its shares
    function approve(uint256 _ownerSeed, uint256 _spenderSeed, uint256 _amount) external {
        _startAction(ACTION_APPROVE);

        address owner = _actor(_ownerSeed);
        address spender = _actor(_spenderSeed);
        _amount = _bound(_amount, 1, type(uint256).max);

        _prank(owner);
        shares.approve(spender, _amount);
    }

    /// @notice An actor spends its allowance to move another actor's shares to an actor
    function transferFrom(uint256 _ownerSeed, uint256 _spenderSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_TRANSFER_FROM);

        (bool hasShares,) = _findActorWithShares(_ownerSeed);
        if (!hasShares) {
            _skip("no actor with shares");
            return;
        }
        (bool found, address owner, address spender) = __findOwnerAndSpender(_ownerSeed, _spenderSeed);
        if (!found) {
            _skip("no allowance");
            return;
        }
        address to = _actor(_toSeed);
        uint256 allowance = shares.allowance(owner, spender);
        uint256 balance = shares.balanceOf(owner);
        _amount = _bound(_amount, 1, _min(allowance, balance));

        _prank(spender);
        shares.transferFrom(owner, to, _amount);
    }

    /// @notice An actor sends the asset straight to Shares, outside any flow: up to `MAX_DONATION_ASSETS`, or up to
    /// `MAX_INFLATION_RUN_DONATION_ASSETS` in an inflation run
    function donateAsset(uint256 _actorSeed, uint256 _assets) external {
        _startAction(ACTION_DONATE_ASSET);

        address actor = _actor(_actorSeed);
        uint256 balance = asset.balanceOf(actor);
        if (balance == 0) {
            _skip("no asset balance");
            return;
        }
        // In an inflation run, uniform over the whole range (so most donations are above 1e13 wei): with the fuzzed
        // amount as is, its bias towards small inputs kept donations too small to inflate a vault often enough
        _assets = _isInflationRun(_actorSeed)
            ? _boundUniform(_assets, 1, _min(balance, MAX_INFLATION_RUN_DONATION_ASSETS))
            : _bound(_assets, 1, _min(balance, MAX_DONATION_ASSETS));

        _prank(actor);
        asset.transfer(address(shares), _assets);

        ghosts.recordSharesAssetDonation(_assets);
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev First (owner, spender) pair, starting at the seeded one, where the owner holds any shares and has approved
    /// the spender for any amount (dust included)
    function __findOwnerAndSpender(uint256 _ownerSeed, uint256 _spenderSeed)
        private
        view
        returns (bool found_, address owner_, address spender_)
    {
        uint256 actorsCount = _actorsCount();
        for (uint256 i; i < actorsCount; i++) {
            owner_ = _actor(_ownerSeed % actorsCount + i);
            if (shares.balanceOf(owner_) == 0) continue;

            for (uint256 j; j < actorsCount; j++) {
                spender_ = _actor(_spenderSeed % actorsCount + j);
                if (shares.allowance(owner_, spender_) > 0) return (true, owner_, spender_);
            }
        }
    }
}
