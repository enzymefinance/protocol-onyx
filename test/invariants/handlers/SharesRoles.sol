// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";

/// @title SharesRoles
/// @notice Reads and builds the Shares calls for each per-account role (admin, deposit handler, redeem handler)
library SharesRoles {
    /// @dev Whether Shares says the account holds the role
    function holds(Shares _shares, InvariantGhosts.Role _role, address _account) internal view returns (bool) {
        if (_role == InvariantGhosts.Role.Admin) return _shares.isAdmin(_account);
        if (_role == InvariantGhosts.Role.DepositHandler) return _shares.isDepositHandler(_account);
        return _shares.isRedeemHandler(_account);
    }

    /// @dev Calldata that grants (`_grant`) or revokes the role
    function setRoleCall(InvariantGhosts.Role _role, address _account, bool _grant)
        internal
        pure
        returns (bytes memory)
    {
        if (_role == InvariantGhosts.Role.Admin) {
            return _grant ? abi.encodeCall(Shares.addAdmin, (_account)) : abi.encodeCall(Shares.removeAdmin, (_account));
        }
        if (_role == InvariantGhosts.Role.DepositHandler) {
            return _grant
                ? abi.encodeCall(Shares.addDepositHandler, (_account))
                : abi.encodeCall(Shares.removeDepositHandler, (_account));
        }
        return _grant
            ? abi.encodeCall(Shares.addRedeemHandler, (_account))
            : abi.encodeCall(Shares.removeRedeemHandler, (_account));
    }

    /// @dev The error Shares raises when granting a role the account already holds (`_grant`), or revoking one it
    /// does not hold
    function noOpSelector(InvariantGhosts.Role _role, bool _grant) internal pure returns (bytes4) {
        if (_role == InvariantGhosts.Role.Admin) {
            return _grant
                ? Shares.Shares__AddAdmin__AlreadyAdded.selector
                : Shares.Shares__RemoveAdmin__AlreadyRemoved.selector;
        }
        if (_role == InvariantGhosts.Role.DepositHandler) {
            return _grant
                ? Shares.Shares__AddDepositHandler__AlreadyAdded.selector
                : Shares.Shares__RemoveDepositHandler__AlreadyRemoved.selector;
        }
        return _grant
            ? Shares.Shares__AddRedeemHandler__AlreadyAdded.selector
            : Shares.Shares__RemoveRedeemHandler__AlreadyRemoved.selector;
    }

    function name(InvariantGhosts.Role _role) internal pure returns (string memory) {
        if (_role == InvariantGhosts.Role.Admin) return "admin";
        if (_role == InvariantGhosts.Role.DepositHandler) return "deposit handler";
        return "redeem handler";
    }
}
