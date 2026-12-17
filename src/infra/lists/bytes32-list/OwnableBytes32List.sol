// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <security@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Bytes32ListBase} from "src/infra/lists/bytes32-list/Bytes32ListBase.sol";

/// @title OwnableBytes32List Contract
/// @author Enzyme Foundation <security@enzyme.finance>
/// @notice A bytes32 list that defers authorization to an owner
contract OwnableBytes32List is Bytes32ListBase, OwnableUpgradeable {
    //==================================================================================================================
    // Initialize
    //==================================================================================================================

    function init(address _owner) external initializer {
        __Ownable_init({initialOwner: _owner});
    }

    //==================================================================================================================
    // Required: Bytes32ListBase
    //==================================================================================================================

    /// @inheritdoc Bytes32ListBase
    function isAuth(address _who) public view override returns (bool) {
        return _who == owner();
    }
}
