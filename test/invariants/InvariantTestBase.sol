// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {console2} from "forge-std/console2.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";

import {ValuationHandler} from "src/components/value/ValuationHandler.sol";
import {Shares} from "src/shares/Shares.sol";

import {AccountERC20TrackerHarness} from "test/harnesses/AccountERC20TrackerHarness.sol";
import {ERC7540LikeDepositQueueHarness} from "test/harnesses/ERC7540LikeDepositQueueHarness.sol";
import {ERC7540LikeRedeemQueueHarness} from "test/harnesses/ERC7540LikeRedeemQueueHarness.sol";
import {FeeHandlerHarness} from "test/harnesses/FeeHandlerHarness.sol";
import {ValuationHandlerHarness} from "test/harnesses/ValuationHandlerHarness.sol";
import {MockERC20} from "test/mocks/MockERC20.sol";
import {TestHelpers} from "test/utils/TestHelpers.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {AdminHandler} from "test/invariants/handlers/AdminHandler.sol";
import {DepositQueueHandler} from "test/invariants/handlers/DepositQueueHandler.sol";
import {PrivilegedCallHandler} from "test/invariants/handlers/PrivilegedCallHandler.sol";
import {RedeemQueueHandler} from "test/invariants/handlers/RedeemQueueHandler.sol";
import {SharesHandler} from "test/invariants/handlers/SharesHandler.sol";

/// @title InvariantTestBase
/// @notice Deploys and wires one realistic vault, the ghosts and the handlers, and targets only the handlers
/// @dev Wiring mirrors the queue unit tests. Fixed for the whole run: 6-decimal asset at a manual 1e18 rate that
/// never expires, 4 actors, 3 decoys (no roles at start), zero initial supply. `afterInvariant()` prints the run's
/// call/skip table and logs the fuzzed time; the campaign-wide coverage gate lives in `CoverageInvariants`.
abstract contract InvariantTestBase is TestHelpers {
    uint256 internal constant ACTORS_COUNT = 4;
    uint256 internal constant DECOYS_COUNT = 3;
    uint256 internal constant ACTOR_INITIAL_ASSETS = 1_000_000_000e6;
    uint8 internal constant ASSET_DECIMALS = 6;
    uint128 internal constant ASSET_RATE = 1e18;

    // Vault
    Shares internal shares;
    address internal owner;
    address internal admin = makeAddr("admin");
    /// @dev Where the admin withdraws Shares' assets to; a tracked holder
    address internal sink = makeAddr("sink");
    /// @dev The fee recipient the admin sets for entrance and exit fees; never holds shares
    address internal feeRecipient = makeAddr("feeRecipient");
    MockERC20 internal asset;
    ValuationHandlerHarness internal valuationHandler;
    FeeHandlerHarness internal feeHandler;
    AccountERC20TrackerHarness internal tracker;
    ERC7540LikeDepositQueueHarness internal depositQueue;
    ERC7540LikeRedeemQueueHarness internal redeemQueue;

    // Suite
    InvariantGhosts internal ghosts;
    AdminHandler internal adminHandler;
    DepositQueueHandler internal depositQueueHandler;
    PrivilegedCallHandler internal privilegedCallHandler;
    RedeemQueueHandler internal redeemQueueHandler;
    SharesHandler internal sharesHandler;

    uint256 internal initialSupply;
    uint256 internal startTimestamp;

    function setUp() public virtual {
        _deployVault();

        ghosts = new InvariantGhosts();
        _setUpActorsAndHolders();

        _deployHandlers();
        _targetHandlers();
        _excludeNonHandlers();

        initialSupply = shares.totalSupply();
        startTimestamp = block.timestamp;
    }

    //==================================================================================================================
    // Setup
    //==================================================================================================================

    function _deployVault() internal virtual {
        shares = createShares();
        owner = shares.owner();

        vm.prank(owner);
        shares.addAdmin(admin);

        asset = new MockERC20(ASSET_DECIMALS);

        valuationHandler = new ValuationHandlerHarness(address(shares));
        feeHandler = new FeeHandlerHarness(address(shares));
        tracker = new AccountERC20TrackerHarness(address(shares));
        depositQueue = new ERC7540LikeDepositQueueHarness(address(shares));
        redeemQueue = new ERC7540LikeRedeemQueueHarness(address(shares));

        vm.startPrank(admin);
        shares.setValuationHandler(address(valuationHandler));
        shares.setFeeHandler(address(feeHandler));
        shares.addDepositHandler(address(depositQueue));
        shares.addRedeemHandler(address(redeemQueue));

        depositQueue.setAsset(address(asset));
        redeemQueue.setAsset(address(asset));
        feeHandler.setFeeAsset(address(asset));

        valuationHandler.setAssetRate(
            ValuationHandler.AssetRateInput({asset: address(asset), rate: ASSET_RATE, expiry: type(uint40).max})
        );
        tracker.addAsset(address(asset));
        valuationHandler.addPositionTracker(address(tracker));
        vm.stopPrank();

        tracker.init(address(shares));
    }

    function _setUpActorsAndHolders() internal virtual {
        for (uint256 i; i < ACTORS_COUNT; i++) {
            address actor = makeAddr(string.concat("actor", vm.toString(i)));
            ghosts.addActor(actor);

            asset.mintTo(actor, ACTOR_INITIAL_ASSETS);
            vm.prank(actor);
            asset.approve(address(depositQueue), type(uint256).max);
        }

        for (uint256 i; i < DECOYS_COUNT; i++) {
            ghosts.addDecoy(makeAddr(string.concat("decoy", vm.toString(i))));
        }

        ghosts.addTrackedHolder(address(depositQueue));
        ghosts.addTrackedHolder(address(redeemQueue));
        ghosts.addTrackedHolder(sink);

        _setUpGhostRoles();
    }

    /// @dev The roles and component pointers Shares starts with, and every account whose roles are compared with
    /// Shares after each call
    function _setUpGhostRoles() internal virtual {
        address[] memory accounts = ghosts.getTrackedHolders();
        for (uint256 i; i < accounts.length; i++) {
            ghosts.trackRoleAccount(accounts[i]);
        }
        ghosts.trackRoleAccount(owner);
        ghosts.trackRoleAccount(feeRecipient);
        ghosts.trackRoleAccount(address(feeHandler));
        ghosts.trackRoleAccount(address(valuationHandler));

        ghosts.setRole(InvariantGhosts.Role.Admin, admin, true);
        ghosts.setRole(InvariantGhosts.Role.DepositHandler, address(depositQueue), true);
        ghosts.setRole(InvariantGhosts.Role.RedeemHandler, address(redeemQueue), true);

        ghosts.setPointers({
            _owner: owner,
            _feeHandler: address(feeHandler),
            _valuationHandler: address(valuationHandler),
            _sharesTransferValidator: address(0)
        });
    }

    function _deployHandlers() internal virtual {
        depositQueueHandler = new DepositQueueHandler({_ghosts: ghosts, _depositQueue: depositQueue, _admin: admin});
        redeemQueueHandler = new RedeemQueueHandler({_ghosts: ghosts, _redeemQueue: redeemQueue, _admin: admin});
        sharesHandler = new SharesHandler({_ghosts: ghosts, _shares: shares, _asset: asset});
        adminHandler = new AdminHandler({
            _ghosts: ghosts,
            _shares: shares,
            _asset: asset,
            _depositQueue: depositQueue,
            _redeemQueue: redeemQueue,
            _feeHandler: feeHandler,
            _valuationHandler: valuationHandler,
            _owner: owner,
            _admin: admin,
            _sink: sink,
            _feeRecipient: feeRecipient
        });
        privilegedCallHandler =
            new PrivilegedCallHandler({_ghosts: ghosts, _shares: shares, _asset: asset, _sink: sink});
    }

    function _targetHandlers() internal virtual {
        bytes4[] memory depositQueueSelectors = new bytes4[](4);
        depositQueueSelectors[0] = DepositQueueHandler.requestDeposit.selector;
        depositQueueSelectors[1] = DepositQueueHandler.cancelDeposit.selector;
        depositQueueSelectors[2] = DepositQueueHandler.executeDepositRequests.selector;
        depositQueueSelectors[3] = DepositQueueHandler.donateAsset.selector;
        _targetHandler(address(depositQueueHandler), depositQueueSelectors);

        bytes4[] memory redeemQueueSelectors = new bytes4[](4);
        redeemQueueSelectors[0] = RedeemQueueHandler.requestRedeem.selector;
        redeemQueueSelectors[1] = RedeemQueueHandler.cancelRedeem.selector;
        redeemQueueSelectors[2] = RedeemQueueHandler.executeRedeemRequests.selector;
        redeemQueueSelectors[3] = RedeemQueueHandler.donateShares.selector;
        _targetHandler(address(redeemQueueHandler), redeemQueueSelectors);

        bytes4[] memory sharesSelectors = new bytes4[](4);
        sharesSelectors[0] = SharesHandler.transfer.selector;
        sharesSelectors[1] = SharesHandler.transferFrom.selector;
        sharesSelectors[2] = SharesHandler.approve.selector;
        sharesSelectors[3] = SharesHandler.donateAsset.selector;
        _targetHandler(address(sharesHandler), sharesSelectors);

        bytes4[] memory adminSelectors = new bytes4[](9);
        adminSelectors[0] = AdminHandler.setDepositMinRequestDuration.selector;
        adminSelectors[1] = AdminHandler.setRedeemMinRequestDuration.selector;
        adminSelectors[2] = AdminHandler.withdrawAssetTo.selector;
        adminSelectors[3] = AdminHandler.updateShareValue.selector;
        adminSelectors[4] = AdminHandler.setEntranceFee.selector;
        adminSelectors[5] = AdminHandler.setExitFee.selector;
        adminSelectors[6] = AdminHandler.claimFees.selector;
        adminSelectors[7] = AdminHandler.grantDecoyRole.selector;
        adminSelectors[8] = AdminHandler.revokeDecoyRole.selector;
        _targetHandler(address(adminHandler), adminSelectors);

        bytes4[] memory privilegedCallSelectors = new bytes4[](6);
        privilegedCallSelectors[0] = PrivilegedCallHandler.mintFor.selector;
        privilegedCallSelectors[1] = PrivilegedCallHandler.burnFor.selector;
        privilegedCallSelectors[2] = PrivilegedCallHandler.authTransfer.selector;
        privilegedCallSelectors[3] = PrivilegedCallHandler.authTransferFrom.selector;
        privilegedCallSelectors[4] = PrivilegedCallHandler.withdrawAssetTo.selector;
        privilegedCallSelectors[5] = PrivilegedCallHandler.callSetter.selector;
        _targetHandler(address(privilegedCallHandler), privilegedCallSelectors);
    }

    function _excludeNonHandlers() internal virtual {
        excludeContract(address(ghosts));
        excludeContract(address(shares));
        excludeContract(address(asset));
        excludeContract(address(valuationHandler));
        excludeContract(address(feeHandler));
        excludeContract(address(tracker));
        excludeContract(address(depositQueue));
        excludeContract(address(redeemQueue));
    }

    function _targetHandler(address _handler, bytes4[] memory _selectors) internal {
        targetContract(_handler);
        targetSelector(StdInvariant.FuzzSelector({addr: _handler, selectors: _selectors}));
    }

    //==================================================================================================================
    // Coverage
    //==================================================================================================================

    /// @notice Prints this run's call/skip table and logs the fuzzed time. Runs after every run (ghosts reset per
    /// run), so at `-vv` the output shown is the last run's.
    function afterInvariant() public virtual {
        console2.log("Elapsed fuzzed time (s):", block.timestamp - startTimestamp);
        console2.log("action | calls | completed calls | skips (reason: count) | invalid calls (kind: count)");

        string[] memory actions = ghosts.getActions();
        for (uint256 i; i < actions.length; i++) {
            console2.log(_coverageRow(actions[i]));
        }
    }

    /// @dev This run's calls, completed (non-skipped) calls, skips per reason and invalid calls per kind for the action
    function _coverageRow(string memory _action) internal view returns (string memory row_) {
        row_ = string.concat(
            _action,
            " | ",
            vm.toString(ghosts.calls(_action)),
            " | ",
            vm.toString(ghosts.getCompletedCalls(_action)),
            " |"
        );

        string[] memory reasons = ghosts.getSkipReasons(_action);
        for (uint256 i; i < reasons.length; i++) {
            row_ = string.concat(row_, " ", reasons[i], ": ", vm.toString(ghosts.skips(_action, reasons[i])), ";");
        }

        row_ = string.concat(row_, " |");
        string[] memory kinds = ghosts.getInvalidAttemptKinds(_action);
        for (uint256 i; i < kinds.length; i++) {
            row_ = string.concat(row_, " ", kinds[i], ": ", vm.toString(ghosts.invalidAttempts(_action, kinds[i])), ";");
        }
    }
}
