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
/// of its own, failing if any registered handler action never completed (ran without skipping) or any registered
/// invalid-call kind was never attempted (every refusal property in the catalogue was checked at least once)
/// @dev Kept apart from the property invariants so that its counters belong to exactly one invariant function (one
/// campaign whose runs are sequential), and a miss fails this test, not an unrelated property. `afterInvariant()` runs
/// after every run and the ghosts reset per run, so completed and invalid calls are summed across the campaign's runs
/// in process environment variables keyed by this contract's code hash. Forge also calls `afterInvariant()` while
/// shrinking a failed campaign, and a shrink replay can't be told apart from a run, so after a failure the printed
/// totals may include shrink replays. Shrinking only follows a failure, so a passing campaign's totals and gate are
/// exact.
contract CoverageInvariants is InvariantTestBase {
    /// @dev Campaign runs after which every action must have completed, and every registered invalid-call kind must
    /// have been attempted, at least once. From that run on, every `afterInvariant()` asserts it, so in practice both
    /// must happen within the first 56 runs (8 short of the default profile's whole campaign). Per-run coverage cannot
    /// hold: an action or invalid call that needs earlier state (a cancel past `canCancelTime`, a `transferFrom` after
    /// an approval and an execution, a privileged `authTransfer` by a decoy holding a handler role and shares, an early
    /// cancel after a nonzero minimum request duration, a zero-share deposit batch in an inflation run's inflated
    /// vault) misses some runs of `depth` calls by chance. Gating actions only, at 16 runs `authTransfer` missed in 1
    /// of 40 seeded default campaigns, at 32 in none of 60. Gating the invalid-call kinds too, with the handlers' seeds
    /// as they are now (half the runs inflation runs, see `HandlerBase.INFLATION_RUN_ODDS`): at 32 runs 2 of 200
    /// seeded default campaigns failed (both on the deposit zero-share batch), at 48 runs 1 of 400 (the same), at 56
    /// and at 64 runs none of 400. The zero-share batch needs a chain of rare calls within one inflation run (a 1 wei
    /// deposit requested and executed, a share value update after a large donation, then another execution), so it is
    /// what keeps this count high. A campaign with fewer runs (e.g. `FOUNDRY_INVARIANT_RUNS=32`) only prints the table and logs that coverage
    /// was not asserted.
    uint256 internal constant COVERAGE_MIN_CAMPAIGN_RUNS = 56;

    /// @dev Separates the skip reasons seen so far, in their campaign-wide list. No reason may hold it.
    string internal constant REASONS_SEPARATOR = ";";

    /// @notice No per-call property: the gate is checked in `afterInvariant()`. Forge needs one invariant function to
    /// run the campaign, and exactly one keeps the counters to a single campaign.
    /// forge-config: default.invariant.workers = 1
    /// forge-config: ci.invariant.workers = 1
    function invariant_everyActionCompletesDuringTheCampaign() public pure {}

    /// @notice Adds this run's calls, completed calls, skips per reason and invalid calls per kind per action to the
    /// campaign totals, prints them and, once the campaign has done `COVERAGE_MIN_CAMPAIGN_RUNS` runs, asserts every
    /// action completed at least once and every registered invalid-call kind of every action was attempted at least
    /// once
    function afterInvariant() public override {
        uint256 campaignRuns = __addToCampaignCounter("fuzzRuns", 1);
        string[] memory actions = ghosts.getActions();

        console2.log("Campaign runs so far (afterInvariant calls):", campaignRuns);
        console2.log(
            "action | campaign calls | campaign completed calls | campaign skips (reason: count) | campaign invalid calls (kind: count)"
        );

        uint256[] memory campaignCompletedCalls = new uint256[](actions.length);
        uint256[][] memory campaignInvalidCallsPerKind = new uint256[][](actions.length);
        for (uint256 i; i < actions.length; i++) {
            uint256 campaignCalls =
                __addToCampaignCounter(string.concat(actions[i], "_calls"), ghosts.calls(actions[i]));
            campaignCompletedCalls[i] = __addToCampaignCounter(
                string.concat(actions[i], "_completedCalls"), ghosts.getCompletedCalls(actions[i])
            );
            string memory campaignSkips = __addSkipsToCampaign(actions[i]);
            string memory campaignInvalidCalls;
            (campaignInvalidCalls, campaignInvalidCallsPerKind[i]) = __addInvalidCallsToCampaign(actions[i]);

            console2.log(
                string.concat(
                    actions[i],
                    " | ",
                    vm.toString(campaignCalls),
                    " | ",
                    vm.toString(campaignCompletedCalls[i]),
                    " |",
                    campaignSkips,
                    " |",
                    campaignInvalidCalls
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

            string[] memory kinds = ghosts.getInvalidAttemptKinds(actions[i]);
            for (uint256 j; j < kinds.length; j++) {
                assertGt(
                    campaignInvalidCallsPerKind[i][j],
                    0,
                    string.concat(
                        "invalid-call kind never attempted in ",
                        vm.toString(campaignRuns),
                        " runs: ",
                        actions[i],
                        " / ",
                        kinds[j]
                    )
                );
            }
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
            uint256 total = __addToCampaignCounter(__reasonOrKindCounter(reasonsPrefix, runReasons[i]), runCount);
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
            uint256 total = __addToCampaignCounter(__reasonOrKindCounter(reasonsPrefix, reasons[i]), 0);
            cell_ = string.concat(cell_, " ", reasons[i], ": ", vm.toString(total), ";");
        }
    }

    /// @dev Adds this run's invalid calls per kind of `_action` to the campaign totals, and returns every kind
    /// registered for the action with its total (0 included), as a table cell, and the totals in registration order
    /// (the order of `getInvalidAttemptKinds()`). The registered kinds are the same in every run, so unlike skip
    /// reasons they need no campaign-wide list.
    function __addInvalidCallsToCampaign(string memory _action)
        private
        returns (string memory cell_, uint256[] memory totals_)
    {
        string memory kindsPrefix = string.concat(_action, "_invalidCalls");
        string[] memory kinds = ghosts.getInvalidAttemptKinds(_action);
        totals_ = new uint256[](kinds.length);
        for (uint256 i; i < kinds.length; i++) {
            totals_[i] = __addToCampaignCounter(
                __reasonOrKindCounter(kindsPrefix, kinds[i]), ghosts.invalidAttempts(_action, kinds[i])
            );
            cell_ = string.concat(cell_, " ", kinds[i], ": ", vm.toString(totals_[i]), ";");
        }
    }

    /// @dev Name of the campaign counter of one skip reason or invalid-call kind under `_reasonsOrKindsPrefix`
    function __reasonOrKindCounter(string memory _reasonsOrKindsPrefix, string memory _reasonOrKind)
        private
        pure
        returns (string memory)
    {
        return string.concat(_reasonsOrKindsPrefix, "_", vm.toString(keccak256(bytes(_reasonOrKind))));
    }

    function __campaignKey(string memory _name) private view returns (string memory) {
        return string.concat("ONYX_INVARIANT_", vm.toString(address(this).codehash), "_", _name);
    }
}
