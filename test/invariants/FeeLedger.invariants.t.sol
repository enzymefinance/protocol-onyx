// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {InvariantTestBase} from "test/invariants/InvariantTestBase.sol";

/// @title FeeLedgerInvariants
/// @notice Fee ledger invariants, checked after every handler call
/// @dev `[XXX-n]` in assertion messages are property IDs from test/invariants/Invariants.md. One `invariant_*` per
/// property, each naming its ID in its NatSpec; forge checks them all after every call of one shared campaign.
contract FeeLedgerInvariants is InvariantTestBase {
    //==================================================================================================================
    // Fee ledger
    //==================================================================================================================

    /// @notice FEE-1: the FeeHandler's total value owed is exactly the sum of the value it owes each fee recipient
    function invariant_totalValueOwedIsSumOfValueOwedToRecipients() public view {
        address[] memory recipients = ghosts.getFeeRecipients();
        uint256 sumOwed;
        for (uint256 i; i < recipients.length; i++) {
            sumOwed += feeHandler.getValueOwedToUser(recipients[i]);
        }

        assertEq(feeHandler.getTotalValueOwed(), sumOwed, "[FEE-1] total value owed != sum of value owed to recipients");
    }

    /// @notice FEE-2: for every fee recipient, the value the FeeHandler says it owes them is exactly what was settled
    /// to them minus what was claimed on their behalf
    function invariant_valueOwedIsSettledMinusClaimed() public view {
        address[] memory recipients = ghosts.getFeeRecipients();
        for (uint256 i; i < recipients.length; i++) {
            uint256 settled = ghosts.settled(recipients[i]);
            uint256 claimed = ghosts.claimed(recipients[i]);

            // Guards the subtraction below, so a ledger gone wrong fails with a message instead of an underflow
            assertLe(claimed, settled, "[FEE-2] claimed > settled, so settled - claimed cannot be computed");
            assertEq(
                feeHandler.getValueOwedToUser(recipients[i]),
                settled - claimed,
                "[FEE-2] value owed to a fee recipient != settled - claimed"
            );
        }
    }
}
