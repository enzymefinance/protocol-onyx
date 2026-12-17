// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <security@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {ComponentHelpersMixin} from "src/components/utils/ComponentHelpersMixin.sol";
import {Bytes32ListBase} from "src/infra/lists/bytes32-list/Bytes32ListBase.sol";

/// @title SharesOwnedBytes32List Contract
/// @author Enzyme Foundation <security@enzyme.finance>
/// @notice An Onyx Component for managing a list of bytes32 values
contract SharesOwnedBytes32List is Bytes32ListBase, ComponentHelpersMixin {
    //==================================================================================================================
    // Required: Bytes32ListBase
    //==================================================================================================================

    /// @inheritdoc Bytes32ListBase
    function isAuth(address _who) public view override returns (bool) {
        return __isAdminOrOwner(_who);
    }
}
