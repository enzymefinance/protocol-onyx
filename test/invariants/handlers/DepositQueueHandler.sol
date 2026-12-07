// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {ERC7540LikeDepositQueue} from "src/components/issuance/deposit-handlers/ERC7540LikeDepositQueue.sol";

import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {IssuanceQueueHandlerBase} from "test/invariants/handlers/IssuanceQueueHandlerBase.sol";

/// @title DepositQueueHandler
/// @notice Drives the life of a deposit request: actors request, cancel and donate, and the admin executes batches
contract DepositQueueHandler is IssuanceQueueHandlerBase {
    string internal constant ACTION_REQUEST_DEPOSIT = "requestDeposit";
    string internal constant ACTION_CANCEL_DEPOSIT = "cancelDeposit";
    string internal constant ACTION_EXECUTE_DEPOSIT_REQUESTS = "executeDepositRequests";
    string internal constant ACTION_DONATE_ASSET = "donateAssetToDepositQueue";

    /// @dev Largest deposit request, so actors' balances last for a whole run
    uint256 internal constant MAX_REQUEST_ASSETS = 1_000_000e6;
    /// @dev Largest donation
    uint256 internal constant MAX_DONATION_ASSETS = 10_000e6;

    ERC7540LikeDepositQueue internal immutable depositQueue;

    constructor(InvariantGhosts _ghosts, ERC7540LikeDepositQueue _depositQueue, address _admin)
        IssuanceQueueHandlerBase(
            _ghosts, Shares(_depositQueue.share()), IERC20(_depositQueue.asset()), InvariantGhosts.Queue.Deposit, _admin
        )
    {
        depositQueue = _depositQueue;

        _registerAction(ACTION_REQUEST_DEPOSIT);
        _registerAction(ACTION_CANCEL_DEPOSIT);
        _registerAction(ACTION_EXECUTE_DEPOSIT_REQUESTS);
        _registerAction(ACTION_DONATE_ASSET);
    }

    //==================================================================================================================
    // Actions
    //==================================================================================================================

    /// @notice An actor requests a deposit of assets it holds, as its own controller and owner. Amounts are realistic,
    /// with some dust that rounds to 0 shares (see `_boundDustOrRealistic()`).
    function requestDeposit(uint256 _actorSeed, uint256 _assets) external {
        _startAction(ACTION_REQUEST_DEPOSIT);

        address actor = _actor(_actorSeed);
        uint256 balance = asset.balanceOf(actor);
        if (balance == 0) {
            _skip("no asset balance");
            return;
        }
        _assets = _boundDustOrRealistic(_assets, _smallestDepositMintingShares(), _min(balance, MAX_REQUEST_ASSETS));

        _prank(actor);
        uint256 requestId = depositQueue.requestDeposit({_assets: _assets, _controller: actor, _owner: actor});

        _openRequest({_requestId: requestId, _controller: actor, _amount: _assets});
    }

    /// @notice The controller of a pending request cancels it after `canCancelTime`
    function cancelDeposit(uint256 _requestSeed) external {
        _startAction(ACTION_CANCEL_DEPOSIT);
        _cancelRequest(_requestSeed, depositQueue.cancelDeposit);
    }

    /// @notice The admin executes a random subset of the pending deposit requests, without those expected to mint 0
    /// net shares (see `_pickExecutableSubset()`). Any refusal fails the run.
    function executeDepositRequests(uint256 _subsetSeed) external {
        _startAction(ACTION_EXECUTE_DEPOSIT_REQUESTS);

        if (pendingIds.length == 0) {
            _skip("no pending requests");
            return;
        }

        RequestBatch memory batch = _pickExecutableSubset(_subsetSeed, _expectedNetSharesForDeposit);
        if (batch.requestIds.length == 0) {
            _skip("picked only zero-share requests");
            return;
        }

        vm.recordLogs();
        _prank(admin);
        depositQueue.executeDepositRequests(batch.requestIds);
        _recordFeeSettlements(vm.getRecordedLogs());

        // Each executed request should mint its expected net shares and move its assets, as requested, into Shares
        ghosts.recordMint(_expectedTotal(batch));
        ghosts.recordSharesAssetIn(_requestedTotal(batch));

        _closeExecuted(batch);
    }

    /// @notice An actor sends assets straight to the deposit queue, outside any request
    function donateAsset(uint256 _actorSeed, uint256 _assets) external {
        _startAction(ACTION_DONATE_ASSET);

        address actor = _actor(_actorSeed);
        uint256 balance = asset.balanceOf(actor);
        if (balance == 0) {
            _skip("no asset balance");
            return;
        }
        _assets = _bound(_assets, 1, _min(balance, MAX_DONATION_ASSETS));

        _prank(actor);
        asset.transfer(address(depositQueue), _assets);

        ghosts.recordDonation(queue, _assets);
    }
}
