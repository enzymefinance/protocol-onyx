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
import {
    ContinuousFlatRateManagementFeeTrackerHarness
} from "test/harnesses/ContinuousFlatRateManagementFeeTrackerHarness.sol";
import {
    ContinuousFlatRatePerformanceFeeTrackerHarness
} from "test/harnesses/ContinuousFlatRatePerformanceFeeTrackerHarness.sol";
import {ERC7540LikeDepositQueueHarness} from "test/harnesses/ERC7540LikeDepositQueueHarness.sol";
import {ERC7540LikeRedeemQueueHarness} from "test/harnesses/ERC7540LikeRedeemQueueHarness.sol";
import {FeeHandlerHarness} from "test/harnesses/FeeHandlerHarness.sol";
import {SharesBurnHandlerHarness} from "test/harnesses/SharesBurnHandlerHarness.sol";
import {SharesMintHandlerHarness} from "test/harnesses/SharesMintHandlerHarness.sol";
import {SyncDepositHandlerHarness} from "test/harnesses/SyncDepositHandlerHarness.sol";
import {SyncRedeemHandlerHarness} from "test/harnesses/SyncRedeemHandlerHarness.sol";
import {ValuationHandlerHarness} from "test/harnesses/ValuationHandlerHarness.sol";
import {MockERC20} from "test/mocks/MockERC20.sol";
import {TestHelpers} from "test/utils/TestHelpers.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {AdminHandler} from "test/invariants/handlers/AdminHandler.sol";
import {DepositQueueHandler} from "test/invariants/handlers/DepositQueueHandler.sol";
import {FeeAdminHandler} from "test/invariants/handlers/FeeAdminHandler.sol";
import {MintBurnAdminHandler} from "test/invariants/handlers/MintBurnAdminHandler.sol";
import {PrivilegedCallHandler} from "test/invariants/handlers/PrivilegedCallHandler.sol";
import {RedeemQueueHandler} from "test/invariants/handlers/RedeemQueueHandler.sol";
import {SharesHandler} from "test/invariants/handlers/SharesHandler.sol";
import {SyncIssuanceHandler} from "test/invariants/handlers/SyncIssuanceHandler.sol";
import {ValuationAdminHandler} from "test/invariants/handlers/ValuationAdminHandler.sol";

/// @title InvariantTestBase
/// @notice Deploys and wires one realistic vault, the ghosts and the handlers, and targets only the handlers
/// @dev The deposit and redeem queues are wired as in the queue unit tests; the mint and burn handlers and the sync
/// deposit and redeem handlers are each wired in a setup step of their own (see below). Fixed for the whole run: the
/// 6-decimal asset, 4 actors, 3 decoys (each
/// holding fixed handler roles), a pool of 3 fee recipients, and both continuous flat-rate fee trackers (management and
/// performance), which stay wired to the FeeHandler and are never swapped or disabled, so dynamic fees settle on every
/// share value update. Each run starts with zero supply, the asset at a manual 1e18 rate that never expires, the
/// management fee at 2% and the performance fee at 20% (no hurdle), each owed to a pool member, and no entrance or
/// exit fee; handlers may change the rate and the fee settings. `afterInvariant()` prints the run's call/skip table
/// and logs the fuzzed time; the campaign-wide coverage gate lives in `CoverageInvariants`.
/// Issuance components besides both queues, all registered on Shares and fixed for the whole run: a mint handler (a
/// deposit handler) and a burn handler (a redeem handler), with no hooks, which only the admin calls, to mint and burn
/// share batches for actors and decoys (`_deployMintAndBurnHandlers()`); and a sync deposit handler and a sync redeem
/// handler on the vault's asset, with share price staleness checks disabled and no depositor allowlist
/// (`_deploySyncIssuance()`). Actors approve both the deposit queue and the sync deposit handler for the asset.
abstract contract InvariantTestBase is TestHelpers {
    uint256 internal constant ACTORS_COUNT = 4;
    uint256 internal constant DECOYS_COUNT = 3;
    /// @dev The decoy that is a deposit handler but not a redeem handler (see `_setUpDecoyRoles()`)
    uint256 internal constant DEPOSIT_ONLY_DECOY_INDEX = 0;
    /// @dev The decoy that is a redeem handler but not a deposit handler (see `_setUpDecoyRoles()`)
    uint256 internal constant REDEEM_ONLY_DECOY_INDEX = 1;
    uint256 internal constant ACTOR_INITIAL_ASSETS = 1_000_000_000e6;
    uint8 internal constant ASSET_DECIMALS = 6;
    uint128 internal constant ASSET_RATE = 1e18;
    uint256 internal constant FEE_RECIPIENTS_COUNT = 3;
    /// @dev Starting management fee rate (bps per year) and performance fee rate (bps of the gain above the high-water
    /// mark): nonzero, so dynamic fees settle from the first share value update
    uint16 internal constant MANAGEMENT_FEE_RATE_BPS = 200;
    uint16 internal constant PERFORMANCE_FEE_RATE_BPS = 2_000;

    // Vault
    Shares internal shares;
    address internal owner;
    address internal admin = makeAddr("admin");
    /// @dev Where the admin withdraws Shares' assets to; a tracked holder
    address internal sink = makeAddr("sink");
    MockERC20 internal asset;
    ValuationHandlerHarness internal valuationHandler;
    FeeHandlerHarness internal feeHandler;
    AccountERC20TrackerHarness internal tracker;
    ContinuousFlatRateManagementFeeTrackerHarness internal managementFeeTracker;
    ContinuousFlatRatePerformanceFeeTrackerHarness internal performanceFeeTracker;
    ERC7540LikeDepositQueueHarness internal depositQueue;
    ERC7540LikeRedeemQueueHarness internal redeemQueue;
    /// @dev A deposit handler the admin mints share batches through; no pre-mint hook
    SharesMintHandlerHarness internal mintHandler;
    /// @dev A redeem handler the admin burns share batches through; no pre-burn hook
    SharesBurnHandlerHarness internal burnHandler;
    /// @dev A deposit handler actors deposit the asset through for shares at once; no depositor allowlist
    SyncDepositHandlerHarness internal syncDepositHandler;
    /// @dev A redeem handler actors redeem shares through for the asset at once
    SyncRedeemHandlerHarness internal syncRedeemHandler;

    // Suite
    InvariantGhosts internal ghosts;
    AdminHandler internal adminHandler;
    DepositQueueHandler internal depositQueueHandler;
    FeeAdminHandler internal feeAdminHandler;
    MintBurnAdminHandler internal mintBurnAdminHandler;
    PrivilegedCallHandler internal privilegedCallHandler;
    RedeemQueueHandler internal redeemQueueHandler;
    SharesHandler internal sharesHandler;
    SyncIssuanceHandler internal syncIssuanceHandler;
    ValuationAdminHandler internal valuationAdminHandler;

    uint256 internal initialSupply;
    uint256 internal startTimestamp;

    function setUp() public virtual {
        _deployVault();

        ghosts = new InvariantGhosts();
        _setUpActorsAndHolders();
        _setUpDecoyRoles();
        _setUpFeeTrackers();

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
        managementFeeTracker = new ContinuousFlatRateManagementFeeTrackerHarness(address(shares));
        performanceFeeTracker = new ContinuousFlatRatePerformanceFeeTrackerHarness(address(shares));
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

        _deployMintAndBurnHandlers();
        _deploySyncIssuance();
    }

    /// @dev The mint handler and the burn handler, registered on Shares as a deposit handler and a redeem handler,
    /// with no pre-mint or pre-burn hook; only the admin calls them
    function _deployMintAndBurnHandlers() internal virtual {
        mintHandler = new SharesMintHandlerHarness(address(shares));
        burnHandler = new SharesBurnHandlerHarness(address(shares));

        vm.startPrank(admin);
        shares.addDepositHandler(address(mintHandler));
        shares.addRedeemHandler(address(burnHandler));
        vm.stopPrank();
    }

    /// @dev The sync deposit and redeem handlers on the vault's asset, registered on Shares, with share price
    /// staleness checks disabled; the depositor allowlist stays unset (any depositor)
    function _deploySyncIssuance() internal virtual {
        syncDepositHandler = new SyncDepositHandlerHarness(address(shares));
        syncRedeemHandler = new SyncRedeemHandlerHarness(address(shares));
        syncDepositHandler.init(address(asset));
        syncRedeemHandler.init(address(asset));

        vm.startPrank(admin);
        shares.addDepositHandler(address(syncDepositHandler));
        shares.addRedeemHandler(address(syncRedeemHandler));
        syncDepositHandler.setMaxSharePriceStaleness(type(uint24).max);
        syncRedeemHandler.setMaxSharePriceStaleness(type(uint24).max);
        vm.stopPrank();
    }

    function _setUpActorsAndHolders() internal virtual {
        for (uint256 i; i < ACTORS_COUNT; i++) {
            address actor = makeAddr(string.concat("actor", vm.toString(i)));
            ghosts.addActor(actor);

            asset.mintTo(actor, ACTOR_INITIAL_ASSETS);
            vm.startPrank(actor);
            asset.approve(address(depositQueue), type(uint256).max);
            asset.approve(address(syncDepositHandler), type(uint256).max);
            vm.stopPrank();
        }

        for (uint256 i; i < DECOYS_COUNT; i++) {
            ghosts.addDecoy(makeAddr(string.concat("decoy", vm.toString(i))));
        }

        for (uint256 i; i < FEE_RECIPIENTS_COUNT; i++) {
            ghosts.addFeeRecipient(makeAddr(string.concat("feeRecipient", vm.toString(i))));
        }

        ghosts.addTrackedHolder(address(depositQueue));
        ghosts.addTrackedHolder(address(redeemQueue));
        ghosts.addTrackedHolder(sink);
    }

    /// @dev The decoys' handler roles, fixed for the whole run before the handlers are deployed (`PrivilegedCallHandler`
    /// reads them once): the decoy at `DEPOSIT_ONLY_DECOY_INDEX` is only a deposit handler, the one at
    /// `REDEEM_ONLY_DECOY_INDEX` only a redeem handler, and every other one both
    function _setUpDecoyRoles() internal virtual {
        vm.startPrank(admin);
        for (uint256 i; i < DECOYS_COUNT; i++) {
            address decoy = ghosts.getDecoy(i);
            if (i != REDEEM_ONLY_DECOY_INDEX) shares.addDepositHandler(decoy);
            if (i != DEPOSIT_ONLY_DECOY_INDEX) shares.addRedeemHandler(decoy);
        }
        vm.stopPrank();
    }

    /// @dev Wires the management fee to the first pool member and the performance fee to the second, sets their
    /// starting rates, and starts both trackers' clocks: the high-water mark at the current (default) share price and
    /// the management fee's last settlement now
    function _setUpFeeTrackers() internal virtual {
        vm.startPrank(admin);
        feeHandler.setManagementFee({
            _managementFeeTracker: address(managementFeeTracker), _recipient: ghosts.getFeeRecipient(0)
        });
        feeHandler.setPerformanceFee({
            _performanceFeeTracker: address(performanceFeeTracker), _recipient: ghosts.getFeeRecipient(1)
        });
        managementFeeTracker.setRate(MANAGEMENT_FEE_RATE_BPS);
        performanceFeeTracker.setRate(PERFORMANCE_FEE_RATE_BPS);
        performanceFeeTracker.resetHighWaterMark();
        managementFeeTracker.resetLastSettled();
        vm.stopPrank();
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
            _admin: admin,
            _sink: sink
        });
        feeAdminHandler = new FeeAdminHandler({
            _ghosts: ghosts,
            _shares: shares,
            _asset: asset,
            _managementFeeTracker: managementFeeTracker,
            _performanceFeeTracker: performanceFeeTracker,
            _admin: admin
        });
        privilegedCallHandler =
            new PrivilegedCallHandler({_ghosts: ghosts, _shares: shares, _asset: asset, _sink: sink});
        valuationAdminHandler =
            new ValuationAdminHandler({_ghosts: ghosts, _shares: shares, _asset: asset, _admin: admin});
        mintBurnAdminHandler = new MintBurnAdminHandler({
            _ghosts: ghosts,
            _shares: shares,
            _asset: asset,
            _mintHandler: mintHandler,
            _burnHandler: burnHandler,
            _admin: admin
        });
        syncIssuanceHandler = new SyncIssuanceHandler({
            _ghosts: ghosts,
            _shares: shares,
            _asset: asset,
            _syncDepositHandler: syncDepositHandler,
            _syncRedeemHandler: syncRedeemHandler
        });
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

        bytes4[] memory adminSelectors = new bytes4[](3);
        adminSelectors[0] = AdminHandler.setDepositMinRequestDuration.selector;
        adminSelectors[1] = AdminHandler.setRedeemMinRequestDuration.selector;
        adminSelectors[2] = AdminHandler.withdrawAssetTo.selector;
        _targetHandler(address(adminHandler), adminSelectors);

        bytes4[] memory feeAdminSelectors = new bytes4[](8);
        feeAdminSelectors[0] = FeeAdminHandler.setEntranceFee.selector;
        feeAdminSelectors[1] = FeeAdminHandler.setExitFee.selector;
        feeAdminSelectors[2] = FeeAdminHandler.setManagementFeeRecipient.selector;
        feeAdminSelectors[3] = FeeAdminHandler.setPerformanceFeeRecipient.selector;
        feeAdminSelectors[4] = FeeAdminHandler.setManagementFeeRate.selector;
        feeAdminSelectors[5] = FeeAdminHandler.setPerformanceFeeRate.selector;
        feeAdminSelectors[6] = FeeAdminHandler.setHurdleRate.selector;
        feeAdminSelectors[7] = FeeAdminHandler.claimFees.selector;
        _targetHandler(address(feeAdminHandler), feeAdminSelectors);

        bytes4[] memory privilegedCallSelectors = new bytes4[](5);
        privilegedCallSelectors[0] = PrivilegedCallHandler.mintFor.selector;
        privilegedCallSelectors[1] = PrivilegedCallHandler.burnFor.selector;
        privilegedCallSelectors[2] = PrivilegedCallHandler.authTransfer.selector;
        privilegedCallSelectors[3] = PrivilegedCallHandler.authTransferFrom.selector;
        privilegedCallSelectors[4] = PrivilegedCallHandler.withdrawAssetTo.selector;
        _targetHandler(address(privilegedCallHandler), privilegedCallSelectors);

        bytes4[] memory valuationAdminSelectors = new bytes4[](2);
        valuationAdminSelectors[0] = ValuationAdminHandler.setAssetRate.selector;
        valuationAdminSelectors[1] = ValuationAdminHandler.updateShareValue.selector;
        _targetHandler(address(valuationAdminHandler), valuationAdminSelectors);

        bytes4[] memory mintBurnAdminSelectors = new bytes4[](2);
        mintBurnAdminSelectors[0] = MintBurnAdminHandler.mint.selector;
        mintBurnAdminSelectors[1] = MintBurnAdminHandler.burn.selector;
        _targetHandler(address(mintBurnAdminHandler), mintBurnAdminSelectors);

        bytes4[] memory syncIssuanceSelectors = new bytes4[](2);
        syncIssuanceSelectors[0] = SyncIssuanceHandler.syncDeposit.selector;
        syncIssuanceSelectors[1] = SyncIssuanceHandler.syncRedeem.selector;
        _targetHandler(address(syncIssuanceHandler), syncIssuanceSelectors);
    }

    function _excludeNonHandlers() internal virtual {
        excludeContract(address(ghosts));
        excludeContract(address(shares));
        excludeContract(address(asset));
        excludeContract(address(valuationHandler));
        excludeContract(address(feeHandler));
        excludeContract(address(tracker));
        excludeContract(address(managementFeeTracker));
        excludeContract(address(performanceFeeTracker));
        excludeContract(address(depositQueue));
        excludeContract(address(redeemQueue));
        excludeContract(address(mintHandler));
        excludeContract(address(burnHandler));
        excludeContract(address(syncDepositHandler));
        excludeContract(address(syncRedeemHandler));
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
        console2.log("action | calls | completed calls | skips (reason: count)");

        string[] memory actions = ghosts.getActions();
        for (uint256 i; i < actions.length; i++) {
            console2.log(_coverageRow(actions[i]));
        }
    }

    /// @dev This run's calls, completed (non-skipped) calls and skips per reason for the action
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
    }
}
