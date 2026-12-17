// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <security@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

/// @title IBytes32List Interface
/// @author Enzyme Foundation <security@enzyme.finance>
interface IBytes32List {
    /// @notice Checks if an item is in the list
    /// @param _item The item to check
    /// @return isInList_ True if the item is in the list
    function isInList(bytes32 _item) external view returns (bool isInList_);

    /// @notice Checks if an account can add and remove items from the list
    /// @param _who The account to check
    /// @return isAuth_ True if the account is authorized
    function isAuth(address _who) external view returns (bool isAuth_);
}
