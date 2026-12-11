// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {console2} from "forge-std/console2.sol";

import {InvariantTestBase} from "test/invariants/InvariantTestBase.sol";

/// @title CoverageInvariants
/// @notice The coverage gate: the same vault and handlers as the Shares and issuance invariants, fuzzed in a campaign
/// of its own, failing if any registered handler action never completed (ran without skipping)
/// @dev Kept apart from the property invariants so that its counters belong to exactly one invariant function (one
/// campaign whose runs are sequential), and a miss fails this test, not an unrelated property. `afterInvariant()` runs
/// after every run, and each run's ghost counters are added to campaign totals kept in process environment variables
/// keyed by this contract's code hash. Since forge 1.10 a run can resume from a snapshot an earlier run reached instead
/// of from `setUp` (snapshot fuzzing), and its ghosts then start with that earlier run's counts, so the printed totals
/// count those calls again. The gate stays sound: every call it counts did run in the campaign, and it only asks for at
/// least one. Forge also calls `afterInvariant()` while shrinking a failed campaign, and a shrink replay can't be told
/// apart from a run, so after a failure the printed totals may include shrink replays.
contract CoverageInvariants is InvariantTestBase {
    /// @dev Campaign runs after which every action must have completed at least once. From that run on, every
    /// `afterInvariant()` asserts it, so in practice it must happen within the first 56 runs (8 short of the default
    /// profile's 64). Per-run coverage cannot hold: an action that needs earlier state (a cancel past
    /// `canCancelTime`, a `transferFrom` after an approval and an execution, a privileged `authTransfer` by a decoy
    /// holding a handler role and shares) misses some runs of `depth` calls by chance. With 56 runs and the default
    /// depth of 100 the gate passed in all of 100 seeded CI-profile and 300 default-profile campaigns on forge 1.10.1,
    /// with the sync deposit and redeem, mint handler and burn handler actions included; every action had completed by
    /// run 11 at the latest (run 4 on the CI profile). The rarest action is still the redeem execute: it completed at
    /// least 23 times (mean 75) per default campaign and at least 392 times (mean 573) per CI-profile campaign. These
    /// counts are the printed totals, so they count the calls of runs resumed from a snapshot again. The rarest of the
    /// new actions is the sync redeem, which completed at least 94 times (mean 200) per default campaign. A campaign
    /// with fewer runs (e.g. `FOUNDRY_INVARIANT_RUNS=32`) only prints the table and logs that
    /// coverage was not asserted.
    uint256 internal constant COVERAGE_MIN_CAMPAIGN_RUNS = 56;

    /// @dev Separates the skip reasons seen so far, in their campaign-wide list. No reason may hold it.
    string internal constant REASONS_SEPARATOR = ";";

    /// @notice No per-call property: the gate is checked in `afterInvariant()`. Forge needs one invariant function to
    /// run the campaign, and exactly one keeps the counters to a single campaign.
    /// forge-config: default.invariant.workers = 1
    /// forge-config: ci.invariant.workers = 1
    function invariant_everyActionCompletesDuringTheCampaign() public pure {}

    /// @notice Adds this run's calls, completed calls and skips per reason per action to the campaign totals, prints
    /// them and, once the campaign has done `COVERAGE_MIN_CAMPAIGN_RUNS` runs, asserts every action completed at least
    /// once
    function afterInvariant() public override {
        uint256 campaignRuns = __addToCampaignCounter("fuzzRuns", 1);
        string[] memory actions = ghosts.getActions();

        console2.log("Campaign runs so far (afterInvariant calls):", campaignRuns);
        console2.log("action | campaign calls | campaign completed calls | campaign skips (reason: count)");

        uint256[] memory campaignCompletedCalls = new uint256[](actions.length);
        for (uint256 i; i < actions.length; i++) {
            uint256 campaignCalls =
                __addToCampaignCounter(string.concat(actions[i], "_calls"), ghosts.calls(actions[i]));
            campaignCompletedCalls[i] = __addToCampaignCounter(
                string.concat(actions[i], "_completedCalls"), ghosts.getCompletedCalls(actions[i])
            );
            string memory campaignSkips = __addSkipsToCampaign(actions[i]);

            console2.log(
                string.concat(
                    actions[i],
                    " | ",
                    vm.toString(campaignCalls),
                    " | ",
                    vm.toString(campaignCompletedCalls[i]),
                    " |",
                    campaignSkips
                )
            );
        }

        if (campaignRuns < COVERAGE_MIN_CAMPAIGN_RUNS) {
            console2.log("Coverage not asserted: fewer campaign fuzz runs than", COVERAGE_MIN_CAMPAIGN_RUNS);
            return;
        }

        for (uint256 i; i < actions.length; i++) {
            assertGt(
                campaignCompletedCalls[i],
                0,
                string.concat(
                    "action never completed without skipping in ", vm.toString(campaignRuns), " runs: ", actions[i]
                )
            );
        }
    }

    /// @dev Adds `_amount` to a campaign-wide counter (process environment, survives the per-run state reset) and
    /// returns the new total. Sound only because this contract's runs are sequential (one invariant function, one
    /// worker).
    function __addToCampaignCounter(string memory _name, uint256 _amount) private returns (uint256 total_) {
        string memory key = __campaignKey(_name);
        total_ = vm.envOr(key, uint256(0)) + _amount;
        vm.setEnv(key, vm.toString(total_));
    }

    /// @dev Adds this run's skips per reason of `_action` to the campaign totals, and returns every reason seen so far
    /// in the campaign with its total, as a table cell. Skip reasons are only known once they occur, so the reasons
    /// seen are kept in a campaign-wide list; each one's counter is keyed by its hash, since reasons hold characters an
    /// environment variable name cannot.
    function __addSkipsToCampaign(string memory _action) private returns (string memory cell_) {
        string memory reasonsPrefix = string.concat(_action, "_skips");
        string memory listKey = __campaignKey(string.concat(reasonsPrefix, "_list"));
        string memory campaignReasons = vm.envOr(listKey, string(""));

        string[] memory runReasons = ghosts.getSkipReasons(_action);
        for (uint256 i; i < runReasons.length; i++) {
            assertFalse(
                vm.contains(runReasons[i], REASONS_SEPARATOR),
                string.concat("skip reason holds the list separator: ", runReasons[i])
            );

            uint256 runCount = ghosts.skips(_action, runReasons[i]);
            uint256 total = __addToCampaignCounter(__reasonCounter(reasonsPrefix, runReasons[i]), runCount);
            if (total == runCount) {
                campaignReasons = bytes(campaignReasons).length == 0
                    ? runReasons[i]
                    : string.concat(campaignReasons, REASONS_SEPARATOR, runReasons[i]);
            }
        }
        vm.setEnv(listKey, campaignReasons);

        if (bytes(campaignReasons).length == 0) return "";
        string[] memory reasons = vm.split(campaignReasons, REASONS_SEPARATOR);
        for (uint256 i; i < reasons.length; i++) {
            uint256 total = __addToCampaignCounter(__reasonCounter(reasonsPrefix, reasons[i]), 0);
            cell_ = string.concat(cell_, " ", reasons[i], ": ", vm.toString(total), ";");
        }
    }

    /// @dev Name of the campaign counter of one skip reason under `_reasonsPrefix`
    function __reasonCounter(string memory _reasonsPrefix, string memory _reason) private pure returns (string memory) {
        return string.concat(_reasonsPrefix, "_", vm.toString(keccak256(bytes(_reason))));
    }

    function __campaignKey(string memory _name) private view returns (string memory) {
        return string.concat("ONYX_INVARIANT_", vm.toString(address(this).codehash), "_", _name);
    }
}
