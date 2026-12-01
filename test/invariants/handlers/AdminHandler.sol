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
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";

import {FeeHandler} from "src/components/fees/FeeHandler.sol";
import {ERC7540LikeDepositQueue} from "src/components/issuance/deposit-handlers/ERC7540LikeDepositQueue.sol";
import {ERC7540LikeRedeemQueue} from "src/components/issuance/redeem-handlers/ERC7540LikeRedeemQueue.sol";
import {ValuationHandler} from "src/components/value/ValuationHandler.sol";
import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {HandlerBase} from "test/invariants/handlers/HandlerBase.sol";
import {SharesRoles} from "test/invariants/handlers/SharesRoles.sol";

/// @title AdminHandler
/// @notice The vault admin's and owner's moves that are not part of a queue's request flow: request durations, the
/// share value, fees, moving assets out of Shares, and granting and revoking the decoys' roles
/// @dev `[XXX-n]` in assertion messages are property IDs from test/invariants/Invariants.md
contract AdminHandler is HandlerBase {
    using SharesRoles for Shares;

    string internal constant ACTION_SET_DEPOSIT_MIN_REQUEST_DURATION = "setDepositMinRequestDuration";
    string internal constant ACTION_SET_REDEEM_MIN_REQUEST_DURATION = "setRedeemMinRequestDuration";
    string internal constant ACTION_WITHDRAW_ASSET_TO = "withdrawAssetTo";
    string internal constant ACTION_UPDATE_SHARE_VALUE = "updateShareValue";
    string internal constant ACTION_SET_ENTRANCE_FEE = "setEntranceFee";
    string internal constant ACTION_SET_EXIT_FEE = "setExitFee";
    string internal constant ACTION_CLAIM_FEES = "claimFees";
    string internal constant ACTION_GRANT_DECOY_ROLE = "grantDecoyRole";
    string internal constant ACTION_REVOKE_DECOY_ROLE = "revokeDecoyRole";

    string internal constant KIND_GRANT_HELD_ROLE = "grant a held role";
    string internal constant KIND_REVOKE_ROLE_NOT_HELD = "revoke a role not held";
    string internal constant KIND_ADMIN_SET_CHANGE_BY_ADMIN = "admin set changed by admin";

    uint256 internal constant ROLES_COUNT = uint256(type(InvariantGhosts.Role).max) + 1;

    uint256 internal constant MAX_MIN_REQUEST_DURATION = 30 days;
    /// @dev About 1 in this many minimum request durations set are 0 (the protocol default, which every run also starts
    /// with); the rest are uniform in [1 second, 30 days], short ones (below the 7-day `max_time_delay`) included. A
    /// hash of the fuzzed duration picks both, since the fuzzer's bias towards 0 and small inputs left too few requests
    /// that could not be cancelled yet: with the plain [0, 30 days] range, early cancels (REQ-3) ran about 2.5 times
    /// less often, and the deposit early cancel missed the first 32 runs in 2 of 40 seeded default campaigns. With 1 in
    /// 4, the redeem early cancel missed the first 48 runs in 3 of 400 seeded default campaigns; with 1 in 8, in none.
    uint256 internal constant ZERO_MIN_REQUEST_DURATION_ODDS = 8;
    /// @dev Highest fee the FeeHandler accepts (just under 100%)
    uint256 internal constant MAX_FEE_BPS = 9_999;
    /// @dev Value (18 decimals) of 1 base unit of the 6-decimal asset at the suite's fixed 1:1 rate
    uint256 internal constant VALUE_PER_ASSET_UNIT = 1e12;

    ERC7540LikeDepositQueue internal immutable depositQueue;
    ERC7540LikeRedeemQueue internal immutable redeemQueue;
    FeeHandler internal immutable feeHandler;
    ValuationHandler internal immutable valuationHandler;
    address internal immutable owner;
    address internal immutable admin;
    /// @dev Where the admin withdraws Shares' assets to (a tracked holder)
    address internal immutable sink;
    /// @dev The only fee recipient the admin ever sets (never holds shares)
    address internal immutable feeRecipient;

    constructor(
        InvariantGhosts _ghosts,
        Shares _shares,
        IERC20 _asset,
        ERC7540LikeDepositQueue _depositQueue,
        ERC7540LikeRedeemQueue _redeemQueue,
        FeeHandler _feeHandler,
        ValuationHandler _valuationHandler,
        address _owner,
        address _admin,
        address _sink,
        address _feeRecipient
    ) HandlerBase(_ghosts, _shares, _asset) {
        depositQueue = _depositQueue;
        redeemQueue = _redeemQueue;
        feeHandler = _feeHandler;
        valuationHandler = _valuationHandler;
        owner = _owner;
        admin = _admin;
        sink = _sink;
        feeRecipient = _feeRecipient;

        _registerAction(ACTION_SET_DEPOSIT_MIN_REQUEST_DURATION);
        _registerAction(ACTION_SET_REDEEM_MIN_REQUEST_DURATION);
        _registerAction(ACTION_WITHDRAW_ASSET_TO);
        _registerAction(ACTION_UPDATE_SHARE_VALUE);
        _registerAction(ACTION_SET_ENTRANCE_FEE);
        _registerAction(ACTION_SET_EXIT_FEE);
        _registerAction(ACTION_CLAIM_FEES);
        _registerAction(ACTION_GRANT_DECOY_ROLE);
        _registerAction(ACTION_REVOKE_DECOY_ROLE);

        _registerInvalidAttemptKind(ACTION_GRANT_DECOY_ROLE, KIND_GRANT_HELD_ROLE);
        _registerInvalidAttemptKind(ACTION_GRANT_DECOY_ROLE, KIND_ADMIN_SET_CHANGE_BY_ADMIN);
        _registerInvalidAttemptKind(ACTION_REVOKE_DECOY_ROLE, KIND_REVOKE_ROLE_NOT_HELD);
        _registerInvalidAttemptKind(ACTION_REVOKE_DECOY_ROLE, KIND_ADMIN_SET_CHANGE_BY_ADMIN);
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

    /// @notice The admin withdraws some of Shares' assets to the sink, which receives exactly the withdrawn amount
    function withdrawAssetTo(uint256 _assets) external {
        _startAction(ACTION_WITHDRAW_ASSET_TO);

        uint256 balance = asset.balanceOf(address(shares));
        if (balance == 0) {
            _skip("Shares holds no assets");
            return;
        }
        _assets = _bound(_assets, 1, balance);

        uint256 sinkBalanceBefore = asset.balanceOf(sink);

        _prank(admin);
        shares.withdrawAssetTo({_asset: address(asset), _to: sink, _amount: _assets});

        assertEq(
            asset.balanceOf(sink), sinkBalanceBefore + _assets, "[PRV-5] sink did not receive the withdrawn assets"
        );

        ghosts.recordSharesAssetOut(_assets);
    }

    /// @notice The admin updates the share value from tracked positions only (`updateShareValue(0)`): Shares' asset
    /// balance is the whole NAV. Skipped when the fees owed exceed it (the FeeHandler cannot net them out), or when the
    /// resulting share value does not fit in 128 bits (a tiny supply against a large NAV).
    function updateShareValue() external {
        _startAction(ACTION_UPDATE_SHARE_VALUE);

        uint256 holdingsValue =
            valuationHandler.convertAssetAmountToValue(address(asset), asset.balanceOf(address(shares)));
        if (feeHandler.getTotalValueOwed() > holdingsValue) {
            _skip("fees owed above holdings");
            return;
        }

        _prank(admin);
        try valuationHandler.updateShareValue(0) {}
        catch (bytes memory revertData) {
            bytes4[] memory allowlist = new bytes4[](1);
            allowlist[0] = SafeCast.SafeCastOverflowedUintDowncast.selector;
            _skipIfAllowlisted({_revertData: revertData, _allowlist: allowlist, _reason: "share value above uint128"});
        }
    }

    /// @notice The admin sets the entrance fee in [0, 9 999] bps, owed to the fee recipient or to no one
    function setEntranceFee(uint256 _feeBps, uint256 _recipientSeed) external {
        _startAction(ACTION_SET_ENTRANCE_FEE);

        uint16 feeBps = uint16(_bound(_feeBps, 0, MAX_FEE_BPS));
        address recipient = __pickFeeRecipient(_recipientSeed);

        _prank(admin);
        feeHandler.setEntranceFee({_feeBps: feeBps, _recipient: recipient});
    }

    /// @notice The admin sets the exit fee in [0, 9 999] bps, owed to the fee recipient or to no one
    function setExitFee(uint256 _feeBps, uint256 _recipientSeed) external {
        _startAction(ACTION_SET_EXIT_FEE);

        uint16 feeBps = uint16(_bound(_feeBps, 0, MAX_FEE_BPS));
        address recipient = __pickFeeRecipient(_recipientSeed);

        _prank(admin);
        feeHandler.setExitFee({_feeBps: feeBps, _recipient: recipient});
    }

    /// @notice The admin claims up to the fees owed to the fee recipient, paid in the asset out of Shares: the claim
    /// reports, and the fee recipient receives, exactly the claimed value in whole asset units, and the value owed to
    /// the fee recipient drops by exactly the claimed value. Skipped
    /// when nothing is owed, when the claim is worth less than 1 asset unit, or when Shares holds fewer assets than
    /// the claim pays.
    function claimFees(uint256 _value) external {
        _startAction(ACTION_CLAIM_FEES);

        uint256 owed = feeHandler.getValueOwedToUser(feeRecipient);
        if (owed == 0) {
            _skip("nothing owed");
            return;
        }
        _value = _bound(_value, owed < VALUE_PER_ASSET_UNIT ? owed : VALUE_PER_ASSET_UNIT, owed);

        // At the fixed 1:1 rate, the claim pays the value in whole asset units, rounded down
        uint256 expectedAssets = _value / VALUE_PER_ASSET_UNIT;
        if (expectedAssets == 0) {
            _skip("claim converts to 0 assets");
            return;
        }

        uint256 recipientBalanceBefore = asset.balanceOf(feeRecipient);
        uint256 sharesAssetsBefore = asset.balanceOf(address(shares));

        _prank(admin);
        try feeHandler.claimFees({_onBehalf: feeRecipient, _value: _value}) returns (uint256 claimedAssets) {
            assertEq(claimedAssets, expectedAssets, "[FEE-1] claimFees reported != claimed value in assets");
        } catch (bytes memory revertData) {
            if (_isInsufficientBalanceOf(revertData, address(shares)) && expectedAssets > sharesAssetsBefore) {
                _skip("Shares short of assets");
                return;
            }
            _rethrow(revertData);
        }

        assertEq(
            asset.balanceOf(feeRecipient),
            recipientBalanceBefore + expectedAssets,
            "[FEE-1] fee recipient did not receive the claimed assets"
        );
        assertEq(
            feeHandler.getValueOwedToUser(feeRecipient),
            owed - _value,
            "[FEE-1] value owed to the fee recipient did not drop by the claimed value"
        );

        ghosts.recordSharesAssetOut(expectedAssets);
    }

    /// @notice The owner grants a decoy the admin role, or the admin or the owner grants a decoy a handler role. On
    /// the seeded decoy and role, granting a role the decoy already holds must revert `AlreadyAdded`, and the admin
    /// (not the owner) sometimes tries to grant the admin role, which must revert.
    function grantDecoyRole(uint256 _decoySeed, uint256 _roleSeed, uint256 _attackSeed) external {
        _startAction(ACTION_GRANT_DECOY_ROLE);
        __setDecoyRole({_grant: true, _decoySeed: _decoySeed, _roleSeed: _roleSeed, _attackSeed: _attackSeed});
    }

    /// @notice The owner revokes a decoy's admin role, or the admin or the owner revokes a decoy's handler role. On
    /// the seeded decoy and role, revoking a role the decoy does not hold must revert `AlreadyRemoved`, and the admin
    /// (not the owner) sometimes tries to revoke the admin role, which must revert.
    function revokeDecoyRole(uint256 _decoySeed, uint256 _roleSeed, uint256 _attackSeed) external {
        _startAction(ACTION_REVOKE_DECOY_ROLE);
        __setDecoyRole({_grant: false, _decoySeed: _decoySeed, _roleSeed: _roleSeed, _attackSeed: _attackSeed});
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev A grant (`_grant`) or revoke only succeeds when it really changes the role, only the owner changes
    /// the admin set, and a successful change flips exactly that role
    function __setDecoyRole(bool _grant, uint256 _decoySeed, uint256 _roleSeed, uint256 _attackSeed) private {
        InvariantGhosts.Role seededRole = InvariantGhosts.Role(_roleSeed % ROLES_COUNT);
        address seededDecoy = _decoy(_decoySeed);

        if (ghosts.hasRole(seededRole, seededDecoy) == _grant) {
            __attemptNoOpRoleChange(seededRole, seededDecoy, _grant);
        }
        if (seededRole == InvariantGhosts.Role.Admin && _attackSeed % 2 == 0) {
            __attemptAdminSetChangeByAdmin(seededDecoy, _grant);
        }

        (bool found, InvariantGhosts.Role role, address decoy) = __findDecoyRole(_decoySeed, _roleSeed, !_grant);
        if (!found) {
            _skip(_grant ? "every decoy holds every role" : "no decoy holds a role");
            return;
        }
        // Only the owner changes the admin set; the admin or the owner changes the handlers
        address caller = role == InvariantGhosts.Role.Admin || (_attackSeed >> 8) % 2 == 0 ? owner : admin;
        __changeDecoyRole(caller, role, decoy, _grant);
    }

    /// @dev The caller grants (`_grant`) or revokes the decoy's role, which really changes it: must succeed and flip
    /// exactly that role
    function __changeDecoyRole(address _caller, InvariantGhosts.Role _role, address _decoy, bool _grant) private {
        string memory change =
            string.concat(__roleChangeIdPrefix(_role), _grant ? " granting " : " revoking ", SharesRoles.name(_role));
        bool heldBefore = shares.holds(_role, _decoy);

        (bool success, bytes memory revertData) =
            _callAs(_caller, address(shares), SharesRoles.setRoleCall(_role, _decoy, _grant));
        assertTrue(success, string.concat(change, " reverted: ", vm.toString(revertData)));

        assertTrue(
            heldBefore != _grant && shares.holds(_role, _decoy) == _grant,
            string.concat(change, " did not flip the role")
        );

        ghosts.setRole(_role, _decoy, _grant);
    }

    /// @dev The owner or the admin grants a role the decoy already holds, or revokes one it does not hold: must revert
    /// `AlreadyAdded` / `AlreadyRemoved`
    function __attemptNoOpRoleChange(InvariantGhosts.Role _role, address _decoy, bool _grant) private {
        _recordInvalidAttempt(_grant ? KIND_GRANT_HELD_ROLE : KIND_REVOKE_ROLE_NOT_HELD);

        _attemptInvalidCall({
            _caller: _role == InvariantGhosts.Role.Admin ? owner : admin,
            _target: address(shares),
            _callData: SharesRoles.setRoleCall(_role, _decoy, _grant),
            _expected: SharesRoles.noOpSelector(_role, _grant),
            _attempt: string.concat(
                __roleChangeIdPrefix(_role),
                _grant ? " granting a held " : " revoking a missing ",
                SharesRoles.name(_role),
                " role"
            )
        });
    }

    /// @dev The admin, who is not the owner, adds or removes an admin: must revert `OwnableUnauthorizedAccount`
    function __attemptAdminSetChangeByAdmin(address _decoy, bool _grant) private {
        _recordInvalidAttempt(KIND_ADMIN_SET_CHANGE_BY_ADMIN);

        _attemptInvalidCall({
            _caller: admin,
            _target: address(shares),
            _callData: SharesRoles.setRoleCall(InvariantGhosts.Role.Admin, _decoy, _grant),
            _expected: OwnableUpgradeable.OwnableUnauthorizedAccount.selector,
            _attempt: "[PRV-8] admin set change by the admin"
        });
    }

    /// @dev The property a role change checks: PRV-8 for the admin role, PRV-6 for a handler role
    function __roleChangeIdPrefix(InvariantGhosts.Role _role) private pure returns (string memory) {
        return _role == InvariantGhosts.Role.Admin ? "[PRV-8]" : "[PRV-6]";
    }

    /// @dev First (role, decoy) pair, starting at the seeded one, where the decoy's role (per the ghosts) is `_holds`
    function __findDecoyRole(uint256 _decoySeed, uint256 _roleSeed, bool _holds)
        private
        view
        returns (bool found_, InvariantGhosts.Role role_, address decoy_)
    {
        uint256 decoysCount = ghosts.getDecoysCount();
        for (uint256 i; i < ROLES_COUNT; i++) {
            role_ = InvariantGhosts.Role((_roleSeed % ROLES_COUNT + i) % ROLES_COUNT);
            for (uint256 j; j < decoysCount; j++) {
                decoy_ = _decoy(_decoySeed % decoysCount + j);
                if (ghosts.hasRole(role_, decoy_) == _holds) return (true, role_, decoy_);
            }
        }
    }

    /// @dev 0 in about 1 in `ZERO_MIN_REQUEST_DURATION_ODDS` calls, otherwise uniform in [1 second, 30 days]
    function __boundMinRequestDuration(uint256 _duration) private pure returns (uint24) {
        if (_oneIn(_duration, ZERO_MIN_REQUEST_DURATION_ODDS)) return 0;
        return uint24(_boundUniform(_duration, 1, MAX_MIN_REQUEST_DURATION));
    }

    /// @dev The fee recipient, or no one (the fee is then not owed to anyone)
    function __pickFeeRecipient(uint256 _seed) private view returns (address) {
        return _seed % 2 == 0 ? feeRecipient : address(0);
    }
}
