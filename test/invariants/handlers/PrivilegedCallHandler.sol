// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";
import {SharesRoles} from "test/invariants/handlers/SharesRoles.sol";

/// @title PrivilegedCallHandler
/// @notice Actors and decoys (callers) try every privileged Shares call. A call must succeed if and only if the
/// caller holds the role at call time, per the ghost role state: share moves (`mintFor`, `burnFor`, `authTransfer`,
/// `authTransferFrom`), `withdrawAssetTo`, and the role and component setters.
/// @dev Each action first lets the seeded caller try, when it lacks the role (must revert with the role error), then
/// runs the call as the first caller, from the seeded one, that holds the role (must succeed). Targets and recipients
/// are actors and decoys only: decoy redeem handlers never burn or pull shares from the redeem queue's escrow (the
/// redeem queue's share balance stays in step with its pending requests, story 3). Setters only flip decoy roles or re-set the current component, so the live queues, fee handler
/// and valuation handler stay wired.
/// `[XXX-n]` in assertion messages are property IDs from test/invariants/Invariants.md.
contract PrivilegedCallHandler is HandlerBase {
    using SharesRoles for Shares;

    string internal constant ACTION_MINT_FOR = "privileged mintFor";
    string internal constant ACTION_BURN_FOR = "privileged burnFor";
    string internal constant ACTION_AUTH_TRANSFER = "privileged authTransfer";
    string internal constant ACTION_AUTH_TRANSFER_FROM = "privileged authTransferFrom";
    string internal constant ACTION_WITHDRAW_ASSET_TO = "privileged withdrawAssetTo";
    string internal constant ACTION_CALL_SETTER = "privileged setter";

    string internal constant KIND_CALLER_WITHOUT_ROLE = "caller without the role";
    string internal constant KIND_OWNER_ONLY_SETTER_BY_NON_OWNER = "owner-only setter by a non-owner";

    /// @dev Largest share amount a privileged caller mints
    uint256 internal constant MAX_MINT_SHARES = 1_000_000e18;

    /// @dev Who may make a privileged call
    enum Permission {
        DepositHandler,
        RedeemHandler,
        /// @dev A deposit or redeem handler (`authTransfer`)
        AnyHandler,
        /// @dev The owner, an admin, a redeem handler or the current fee handler (`withdrawAssetTo`)
        AssetWithdrawer,
        AdminOrOwner
    }

    /// @dev The admin-or-owner setters a caller tries
    enum Setter {
        ToggleDecoyDepositHandler,
        ToggleDecoyRedeemHandler,
        SetFeeHandler,
        SetValuationHandler,
        SetSharesTransferValidator
    }

    uint256 internal constant SETTERS_COUNT = uint256(type(Setter).max) + 1;

    /// @dev Where privileged withdrawals send Shares' assets (a tracked holder)
    address internal immutable sink;

    constructor(InvariantGhosts _ghosts, Shares _shares, IERC20 _asset, address _sink)
        HandlerBase(_ghosts, _shares, _asset)
    {
        sink = _sink;

        _registerAction(ACTION_MINT_FOR);
        _registerAction(ACTION_BURN_FOR);
        _registerAction(ACTION_AUTH_TRANSFER);
        _registerAction(ACTION_AUTH_TRANSFER_FROM);
        _registerAction(ACTION_WITHDRAW_ASSET_TO);
        _registerAction(ACTION_CALL_SETTER);

        // Every action first lets a caller without the role try
        _registerInvalidAttemptKind(ACTION_MINT_FOR, KIND_CALLER_WITHOUT_ROLE);
        _registerInvalidAttemptKind(ACTION_BURN_FOR, KIND_CALLER_WITHOUT_ROLE);
        _registerInvalidAttemptKind(ACTION_AUTH_TRANSFER, KIND_CALLER_WITHOUT_ROLE);
        _registerInvalidAttemptKind(ACTION_AUTH_TRANSFER_FROM, KIND_CALLER_WITHOUT_ROLE);
        _registerInvalidAttemptKind(ACTION_WITHDRAW_ASSET_TO, KIND_CALLER_WITHOUT_ROLE);
        _registerInvalidAttemptKind(ACTION_CALL_SETTER, KIND_OWNER_ONLY_SETTER_BY_NON_OWNER);
        _registerInvalidAttemptKind(ACTION_CALL_SETTER, KIND_CALLER_WITHOUT_ROLE);
    }

    //==================================================================================================================
    // Share moves
    //==================================================================================================================

    /// @notice A caller mints shares to an actor or decoy: succeeds only for a deposit handler
    function mintFor(uint256 _callerSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_MINT_FOR);
        string memory call = "[PRV-1] mintFor";

        address to = _actorOrDecoy(_toSeed);
        _amount = _bound(_amount, 1, MAX_MINT_SHARES);
        bytes memory callData = abi.encodeCall(Shares.mintFor, (to, _amount));

        __attemptWithoutRole({
            _callerSeed: _callerSeed,
            _permission: Permission.DepositHandler,
            _callData: callData,
            _expected: Shares.Shares__OnlyDepositHandler__Unauthorized.selector,
            _attempt: call
        });

        (bool found, address caller) = __findCallerWithPermission(_callerSeed, Permission.DepositHandler);
        if (!found) {
            _skip("no caller holds the role");
            return;
        }

        __callShareMoveWithRole({
            _caller: caller, _callData: callData, _from: address(0), _to: to, _amount: _amount, _label: call
        });

        ghosts.recordMint(_amount);
    }

    /// @notice A caller burns an actor's or decoy's shares: succeeds only for a redeem handler
    function burnFor(uint256 _callerSeed, uint256 _fromSeed, uint256 _amount) external {
        _startAction(ACTION_BURN_FOR);
        string memory call = "[PRV-2] burnFor";

        (bool hasShares, address from) = __findHolderWithShares(_fromSeed);
        _amount = _bound(_amount, 1, hasShares ? shares.balanceOf(from) : 1);
        bytes memory callData = abi.encodeCall(Shares.burnFor, (from, _amount));

        __attemptWithoutRole({
            _callerSeed: _callerSeed,
            _permission: Permission.RedeemHandler,
            _callData: callData,
            _expected: Shares.Shares__OnlyRedeemHandler__Unauthorized.selector,
            _attempt: call
        });

        (bool found, address caller) = __findCallerWithPermission(_callerSeed, Permission.RedeemHandler);
        if (!found) {
            _skip("no caller holds the role");
            return;
        }
        if (!hasShares) {
            _skip("target holds no shares");
            return;
        }

        __callShareMoveWithRole({
            _caller: caller, _callData: callData, _from: from, _to: address(0), _amount: _amount, _label: call
        });

        ghosts.recordBurn(_amount);
    }

    /// @notice A caller moves its own shares to an actor or decoy: succeeds only for a deposit or redeem handler,
    /// and only moves the caller's shares
    function authTransfer(uint256 _callerSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_AUTH_TRANSFER);
        string memory call = "[PRV-3] authTransfer";

        address to = _actorOrDecoy(_toSeed);
        address seededCaller = _actorOrDecoy(_callerSeed);
        uint256 seededBalance = shares.balanceOf(seededCaller);

        __attemptWithoutRole({
            _callerSeed: _callerSeed,
            _permission: Permission.AnyHandler,
            _callData: abi.encodeCall(
                Shares.authTransfer, (to, _bound(_amount, 1, seededBalance > 0 ? seededBalance : 1))
            ),
            _expected: Shares.Shares__AuthTransfer__Unauthorized.selector,
            _attempt: call
        });

        (bool found, address caller) = __findCallerWithPermission(_callerSeed, Permission.AnyHandler);
        if (!found) {
            _skip("no caller holds the role");
            return;
        }
        (found, caller) = __findHandlerWithShares(_callerSeed);
        if (!found) {
            _skip("no handler holds shares");
            return;
        }
        _amount = _bound(_amount, 1, shares.balanceOf(caller));

        __callShareMoveWithRole({
            _caller: caller,
            _callData: abi.encodeCall(Shares.authTransfer, (to, _amount)),
            _from: caller,
            _to: to,
            _amount: _amount,
            _label: call
        });
    }

    /// @notice A caller moves an actor's or decoy's shares to an actor or decoy without approval: succeeds only for a
    /// redeem handler
    function authTransferFrom(uint256 _callerSeed, uint256 _fromSeed, uint256 _toSeed, uint256 _amount) external {
        _startAction(ACTION_AUTH_TRANSFER_FROM);
        string memory call = "[PRV-4] authTransferFrom";

        (bool hasShares, address from) = __findHolderWithShares(_fromSeed);
        address to = _actorOrDecoy(_toSeed);
        _amount = _bound(_amount, 1, hasShares ? shares.balanceOf(from) : 1);
        bytes memory callData = abi.encodeCall(Shares.authTransferFrom, (from, to, _amount));

        __attemptWithoutRole({
            _callerSeed: _callerSeed,
            _permission: Permission.RedeemHandler,
            _callData: callData,
            _expected: Shares.Shares__OnlyRedeemHandler__Unauthorized.selector,
            _attempt: call
        });

        (bool found, address caller) = __findCallerWithPermission(_callerSeed, Permission.RedeemHandler);
        if (!found) {
            _skip("no caller holds the role");
            return;
        }
        if (!hasShares) {
            _skip("target holds no shares");
            return;
        }

        __callShareMoveWithRole({
            _caller: caller, _callData: callData, _from: from, _to: to, _amount: _amount, _label: call
        });
    }

    //==================================================================================================================
    // Asset withdrawals
    //==================================================================================================================

    /// @notice A caller withdraws some of Shares' assets to the sink: succeeds only for the owner, an admin, a redeem
    /// handler or the current fee handler, and moves exactly the amount from Shares to the sink. The seeded actor or decoy tries first when it lacks the role; then the
    /// first allowed caller from the seeded one among actors, decoys, the owner and the fee handler withdraws.
    function withdrawAssetTo(uint256 _callerSeed, uint256 _amount) external {
        _startAction(ACTION_WITHDRAW_ASSET_TO);
        string memory call = "[PRV-5] withdrawAssetTo";

        uint256 balance = asset.balanceOf(address(shares));
        _amount = _bound(_amount, 1, balance > 0 ? balance : 1);
        bytes memory callData = abi.encodeCall(Shares.withdrawAssetTo, (address(asset), sink, _amount));

        __attemptWithoutRole({
            _callerSeed: _callerSeed,
            _permission: Permission.AssetWithdrawer,
            _callData: callData,
            _expected: Shares.Shares__WithdrawAssetTo__Unauthorized.selector,
            _attempt: call
        });

        if (balance == 0) {
            _skip("Shares holds no assets");
            return;
        }
        address caller = __findWithdrawer(_callerSeed);

        uint256 sinkBalanceBefore = asset.balanceOf(sink);

        (bool success, bytes memory revertData) = _callAs(caller, address(shares), callData);
        assertTrue(success, string.concat(call, " by an allowed caller reverted: ", vm.toString(revertData)));

        assertEq(
            asset.balanceOf(sink), sinkBalanceBefore + _amount, string.concat(call, " did not pay the sink the amount")
        );
        assertEq(
            asset.balanceOf(address(shares)),
            balance - _amount,
            string.concat(call, " did not take the amount from Shares")
        );

        ghosts.recordSharesAssetOut(_amount);
    }

    //==================================================================================================================
    // Role and component setters
    //==================================================================================================================

    /// @notice The seeded caller (never the owner) tries to add or remove an admin or to transfer ownership, which
    /// must revert. Then a caller toggles a decoy's handler role or re-sets a component pointer: succeeds only for an
    /// admin or the owner, and flips exactly that role or leaves the pointer as it was.
    function callSetter(uint256 _callerSeed, uint256 _setterSeed, uint256 _decoySeed) external {
        _startAction(ACTION_CALL_SETTER);

        address decoy = _decoy(_decoySeed);
        __attemptOwnerOnlySetter(_actorOrDecoy(_callerSeed), decoy, _setterSeed);

        Setter setter = Setter((_setterSeed >> 8) % SETTERS_COUNT);
        (bytes memory callData, InvariantGhosts.Role role, bool grant) = __setterCall(setter, decoy);
        bool isToggle = setter == Setter.ToggleDecoyDepositHandler || setter == Setter.ToggleDecoyRedeemHandler;
        string memory idPrefix = isToggle ? "[PRV-6]" : "[PRV-7]";

        __attemptWithoutRole({
            _callerSeed: _callerSeed,
            _permission: Permission.AdminOrOwner,
            _callData: callData,
            _expected: Shares.Shares__OnlyAdminOrOwner__Unauthorized.selector,
            _attempt: string.concat(idPrefix, " admin-or-owner setter")
        });

        (bool found, address caller) = __findCallerWithPermission(_callerSeed, Permission.AdminOrOwner);
        if (!found) {
            _skip("no caller holds the role");
            return;
        }

        bool heldBefore = isToggle && shares.holds(role, decoy);

        (bool success, bytes memory revertData) = _callAs(caller, address(shares), callData);
        assertTrue(success, string.concat(idPrefix, " setter by an admin reverted: ", vm.toString(revertData)));

        if (isToggle) {
            assertTrue(
                heldBefore != grant && shares.holds(role, decoy) == grant,
                string.concat("[PRV-6] toggling a decoy's ", SharesRoles.name(role), " role did not flip it")
            );
            ghosts.setRole(role, decoy, grant);
        } else {
            assertEq(
                shares.getFeeHandler(),
                ghosts.feeHandler(),
                "[PRV-7] re-setting a component pointer changed the fee handler"
            );
            assertEq(
                shares.getValuationHandler(),
                ghosts.valuationHandler(),
                "[PRV-7] re-setting a component pointer changed the valuation handler"
            );
            assertEq(
                shares.getSharesTransferValidator(),
                ghosts.sharesTransferValidator(),
                "[PRV-7] re-setting a component pointer changed the shares transfer validator"
            );
        }
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev Whether the account holds the permission, per the ghost role state
    function __hasPermission(address _account, Permission _permission) private view returns (bool) {
        if (_permission == Permission.DepositHandler) {
            return ghosts.hasRole(InvariantGhosts.Role.DepositHandler, _account);
        }
        if (_permission == Permission.RedeemHandler) {
            return ghosts.hasRole(InvariantGhosts.Role.RedeemHandler, _account);
        }
        if (_permission == Permission.AnyHandler) {
            return ghosts.hasRole(InvariantGhosts.Role.DepositHandler, _account)
                || ghosts.hasRole(InvariantGhosts.Role.RedeemHandler, _account);
        }
        if (_permission == Permission.AssetWithdrawer) {
            return ghosts.isAdminOrOwner(_account) || ghosts.hasRole(InvariantGhosts.Role.RedeemHandler, _account)
                || _account == ghosts.feeHandler();
        }
        return ghosts.isAdminOrOwner(_account);
    }

    /// @dev If the seeded caller lacks the permission, it makes the call, which must revert with `_expected`.
    /// `_attempt` starts with the property ID it checks, e.g. `"[PRV-1] mintFor"`
    function __attemptWithoutRole(
        uint256 _callerSeed,
        Permission _permission,
        bytes memory _callData,
        bytes4 _expected,
        string memory _attempt
    ) private {
        address caller = _actorOrDecoy(_callerSeed);
        if (__hasPermission(caller, _permission)) return;

        _recordInvalidAttempt(KIND_CALLER_WITHOUT_ROLE);
        _attemptInvalidCall({
            _caller: caller,
            _target: address(shares),
            _callData: _callData,
            _expected: _expected,
            _attempt: string.concat(_attempt, " by a caller without the role")
        });
    }

    /// @dev A caller holding the role moves `_amount` shares from `_from` to `_to` (`address(0)` for a mint or a
    /// burn). The call must succeed and move exactly that, between exactly those holders. `_label` starts with the
    /// property ID it checks, e.g. `"[PRV-1] mintFor"`
    function __callShareMoveWithRole(
        address _caller,
        bytes memory _callData,
        address _from,
        address _to,
        uint256 _amount,
        string memory _label
    ) private {
        address[] memory holders = ghosts.getTrackedHolders();
        uint256[] memory balancesBefore = _balancesOf(shares, holders);

        (bool success, bytes memory revertData) = _callAs(_caller, address(shares), _callData);
        assertTrue(success, string.concat(_label, " by a caller holding the role reverted: ", vm.toString(revertData)));

        for (uint256 i; i < holders.length; i++) {
            uint256 expected = balancesBefore[i];
            if (holders[i] == _from) expected -= _amount;
            if (holders[i] == _to) expected += _amount;
            assertEq(
                shares.balanceOf(holders[i]),
                expected,
                string.concat(_label, " moved shares other than the amount between the expected holders")
            );
        }
    }

    /// @dev The seeded caller (never the owner) adds or removes a decoy as admin, transfers ownership to it, renounces
    /// ownership or accepts ownership: must revert `OwnableUnauthorizedAccount`. Accepting is tried while the owner has
    /// a transfer to the decoy pending (when the caller is not the decoy), so it fails for an account the transfer is
    /// not to; the transfer is cancelled before returning, so none is pending between calls (ACL-2).
    function __attemptOwnerOnlySetter(address _caller, address _decoy, uint256 _seed) private {
        _recordInvalidAttempt(KIND_OWNER_ONLY_SETTER_BY_NON_OWNER);

        bytes memory callData;
        uint256 kind = _seed % 5;
        if (kind == 0) callData = abi.encodeCall(Shares.addAdmin, (_decoy));
        else if (kind == 1) callData = abi.encodeCall(Shares.removeAdmin, (_decoy));
        else if (kind == 2) callData = abi.encodeCall(OwnableUpgradeable.transferOwnership, (_decoy));
        else if (kind == 3) callData = abi.encodeCall(OwnableUpgradeable.renounceOwnership, ());
        else callData = abi.encodeCall(Ownable2StepUpgradeable.acceptOwnership, ());

        bool transferPending = kind == 4 && _caller != _decoy;
        if (transferPending) __setPendingOwner(_decoy);

        _attemptInvalidCall({
            _caller: _caller,
            _target: address(shares),
            _callData: callData,
            _expected: OwnableUpgradeable.OwnableUnauthorizedAccount.selector,
            _attempt: "[PRV-8] owner-only setter by a non-owner"
        });

        if (transferPending) __setPendingOwner(address(0));
    }

    /// @dev The owner starts an ownership transfer to `_pendingOwner`, or cancels the pending one with `address(0)`
    function __setPendingOwner(address _pendingOwner) private {
        _prank(ghosts.owner());
        shares.transferOwnership(_pendingOwner);
    }

    /// @dev The setter's calldata. A toggle grants the decoy's handler role when it lacks it and revokes it otherwise,
    /// so it always changes the state; pointer setters re-set the current value.
    function __setterCall(Setter _setter, address _decoy)
        private
        view
        returns (bytes memory callData_, InvariantGhosts.Role role_, bool grant_)
    {
        if (_setter == Setter.ToggleDecoyDepositHandler || _setter == Setter.ToggleDecoyRedeemHandler) {
            role_ = _setter == Setter.ToggleDecoyDepositHandler
                ? InvariantGhosts.Role.DepositHandler
                : InvariantGhosts.Role.RedeemHandler;
            grant_ = !ghosts.hasRole(role_, _decoy);
            callData_ = SharesRoles.setRoleCall(role_, _decoy, grant_);
        } else if (_setter == Setter.SetFeeHandler) {
            callData_ = abi.encodeCall(Shares.setFeeHandler, (ghosts.feeHandler()));
        } else if (_setter == Setter.SetValuationHandler) {
            callData_ = abi.encodeCall(Shares.setValuationHandler, (ghosts.valuationHandler()));
        } else {
            callData_ = abi.encodeCall(Shares.setSharesTransferValidator, (ghosts.sharesTransferValidator()));
        }
    }

    /// @dev First actor or decoy, starting at the seeded one, holding the permission
    function __findCallerWithPermission(uint256 _seed, Permission _permission)
        private
        view
        returns (bool found_, address caller_)
    {
        uint256 callersCount = _actorsAndDecoysCount();
        for (uint256 i; i < callersCount; i++) {
            caller_ = _actorOrDecoy(_seed % callersCount + i);
            if (__hasPermission(caller_, _permission)) return (true, caller_);
        }
    }

    /// @dev First allowed `withdrawAssetTo` caller, starting at the seeded one, among the actors, the decoys, the owner
    /// and the current fee handler. The owner and the fee handler always qualify, so the search always succeeds.
    function __findWithdrawer(uint256 _seed) private view returns (address caller_) {
        uint256 actorsAndDecoysCount = _actorsAndDecoysCount();
        uint256 candidatesCount = actorsAndDecoysCount + 2;
        for (uint256 i; i < candidatesCount; i++) {
            uint256 index = (_seed % candidatesCount + i) % candidatesCount;
            if (index < actorsAndDecoysCount) caller_ = _actorOrDecoy(index);
            else caller_ = index == actorsAndDecoysCount ? ghosts.owner() : ghosts.feeHandler();

            if (__hasPermission(caller_, Permission.AssetWithdrawer)) return caller_;
        }
    }

    /// @dev First actor or decoy, starting at the seeded one, that is a deposit or redeem handler and holds shares
    function __findHandlerWithShares(uint256 _seed) private view returns (bool found_, address caller_) {
        uint256 callersCount = _actorsAndDecoysCount();
        for (uint256 i; i < callersCount; i++) {
            caller_ = _actorOrDecoy(_seed % callersCount + i);
            if (__hasPermission(caller_, Permission.AnyHandler) && shares.balanceOf(caller_) > 0) {
                return (true, caller_);
            }
        }
    }

    /// @dev First actor or decoy, starting at the seeded one, holding shares
    function __findHolderWithShares(uint256 _seed) private view returns (bool found_, address holder_) {
        uint256 callersCount = _actorsAndDecoysCount();
        for (uint256 i; i < callersCount; i++) {
            holder_ = _actorOrDecoy(_seed % callersCount + i);
            if (shares.balanceOf(holder_) > 0) return (true, holder_);
        }
    }
}
