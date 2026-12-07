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

/// @title PrivilegedCallHandler
/// @notice Decoys holding a handler role make the privileged Shares share moves (`mintFor`, `burnFor`, `authTransfer`,
/// `authTransferFrom`), and an allowed caller makes `withdrawAssetTo`, so supply and Shares' assets move outside the
/// queues
/// @dev The decoys' roles are fixed in `setUp`, before this handler is deployed, so the constructor reads them from
/// Shares once into fixed caller lists, and each call runs as the seeded member of its list. Targets and recipients
/// are actors and decoys only: decoy redeem handlers never burn or pull shares from the redeem queue's escrow (the
/// redeem queue's share balance stays in step with its pending requests, QUE-2).
contract PrivilegedCallHandler is HandlerBase {
    string internal constant ACTION_MINT_FOR = "privileged mintFor";
    string internal constant ACTION_BURN_FOR = "privileged burnFor";
    string internal constant ACTION_AUTH_TRANSFER = "privileged authTransfer";
    string internal constant ACTION_AUTH_TRANSFER_FROM = "privileged authTransferFrom";
    string internal constant ACTION_WITHDRAW_ASSET_TO = "privileged withdrawAssetTo";

    /// @dev Largest share amount a privileged caller mints
    uint256 internal constant MAX_MINT_SHARES = 1_000_000e18;

    /// @dev Where privileged withdrawals send Shares' assets (a tracked holder)
    address internal immutable sink;

    /// @dev Decoys that are deposit handlers (`mintFor`)
    address[] internal depositHandlerDecoys;
    /// @dev Decoys that are redeem handlers (`burnFor`, `authTransferFrom`)
    address[] internal redeemHandlerDecoys;
    /// @dev Decoys that are deposit or redeem handlers (`authTransfer`)
    address[] internal handlerDecoys;
    /// @dev Allowed `withdrawAssetTo` callers: the redeem handler decoys, the owner and the fee handler
    address[] internal assetWithdrawers;

    /// @dev Reverts if no decoy is a deposit handler or none is a redeem handler: a setup bug
    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset, address _sink)
        HandlerBase(_ghosts, _shares, _asset)
    {
        sink = _sink;

        for (uint256 i; i < ghosts.getDecoysCount(); i++) {
            address decoy = ghosts.getDecoy(i);
            bool isDepositHandler = shares.isDepositHandler(decoy);
            bool isRedeemHandler = shares.isRedeemHandler(decoy);

            if (isDepositHandler) depositHandlerDecoys.push(decoy);
            if (isRedeemHandler) {
                redeemHandlerDecoys.push(decoy);
                assetWithdrawers.push(decoy);
            }
            if (isDepositHandler || isRedeemHandler) handlerDecoys.push(decoy);
        }
        require(depositHandlerDecoys.length > 0, "PrivilegedCallHandler: no decoy is a deposit handler");
        require(redeemHandlerDecoys.length > 0, "PrivilegedCallHandler: no decoy is a redeem handler");

        assetWithdrawers.push(shares.owner());
        assetWithdrawers.push(address(feeHandler));

        _registerAction(ACTION_MINT_FOR);
        _registerAction(ACTION_BURN_FOR);
        _registerAction(ACTION_AUTH_TRANSFER);
        _registerAction(ACTION_AUTH_TRANSFER_FROM);
        _registerAction(ACTION_WITHDRAW_ASSET_TO);
    }

    //==================================================================================================================
    // Share moves
    //==================================================================================================================

    /// @notice A deposit handler mints shares to an actor or decoy
    function mintFor(uint256 _callerSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_MINT_FOR);

        address caller = __pick(depositHandlerDecoys, _callerSeed);
        address to = _actorOrDecoy(_toSeed);
        _amount = _bound(_amount, 1, MAX_MINT_SHARES);

        _prank(caller);
        shares.mintFor(to, _amount);

        ghosts.recordMint(_amount);
    }

    /// @notice A redeem handler burns an actor's or decoy's shares
    function burnFor(uint256 _callerSeed, uint256 _fromSeed, uint256 _amount) external {
        _startAction(ACTION_BURN_FOR);

        (bool found, address from) = _findHolderWithShares(_fromSeed, _actorsAndDecoysCount(), _actorOrDecoy);
        if (!found) {
            _skip("target holds no shares");
            return;
        }
        address caller = __pick(redeemHandlerDecoys, _callerSeed);
        _amount = _bound(_amount, 1, shares.balanceOf(from));

        _prank(caller);
        shares.burnFor(from, _amount);

        ghosts.recordBurn(_amount);
    }

    /// @notice A deposit or redeem handler holding shares moves some of them to an actor or decoy
    function authTransfer(uint256 _callerSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_AUTH_TRANSFER);

        (bool found, address caller) = _findHolderWithShares(_callerSeed, handlerDecoys.length, __handlerDecoy);
        if (!found) {
            _skip("no handler holds shares");
            return;
        }
        address to = _actorOrDecoy(_toSeed);
        _amount = _bound(_amount, 1, shares.balanceOf(caller));

        _prank(caller);
        shares.authTransfer(to, _amount);
    }

    /// @notice A redeem handler moves an actor's or decoy's shares to an actor or decoy without approval
    function authTransferFrom(uint256 _callerSeed, uint256 _fromSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_AUTH_TRANSFER_FROM);

        (bool found, address from) = _findHolderWithShares(_fromSeed, _actorsAndDecoysCount(), _actorOrDecoy);
        if (!found) {
            _skip("target holds no shares");
            return;
        }
        address caller = __pick(redeemHandlerDecoys, _callerSeed);
        address to = _actorOrDecoy(_toSeed);
        _amount = _bound(_amount, 1, shares.balanceOf(from));

        _prank(caller);
        shares.authTransferFrom(from, to, _amount);
    }

    //==================================================================================================================
    // Asset withdrawals
    //==================================================================================================================

    /// @notice An allowed caller (a redeem handler decoy, the owner or the fee handler, picked by seed) withdraws some
    /// of Shares' assets to the sink
    function withdrawAssetTo(uint256 _callerSeed, uint256 _amount) external {
        _startAction(ACTION_WITHDRAW_ASSET_TO);

        uint256 balance = asset.balanceOf(address(shares));
        if (balance == 0) {
            _skip("Shares holds no assets");
            return;
        }
        address caller = __pick(assetWithdrawers, _callerSeed);
        _amount = _bound(_amount, 1, balance);

        _prank(caller);
        shares.withdrawAssetTo({_asset: address(asset), _to: sink, _amount: _amount});

        ghosts.recordSharesAssetOut(_amount);
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev The member of a (nonempty) caller list picked by seed
    function __pick(address[] storage _callers, uint256 _seed) private view returns (address) {
        return _callers[_seed % _callers.length];
    }

    /// @dev The handler decoy at `_index` (for `_findHolderWithShares()`)
    function __handlerDecoy(uint256 _index) private view returns (address) {
        return handlerDecoys[_index];
    }
}
