// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {ERC7540LikeDepositQueue} from "src/components/issuance/deposit-handlers/ERC7540LikeDepositQueue.sol";
import {ERC7540LikeRedeemQueue} from "src/components/issuance/redeem-handlers/ERC7540LikeRedeemQueue.sol";
import {Shares} from "src/shares/Shares.sol";

import {InvariantGhosts} from "test/invariants/InvariantGhosts.sol";
import {InvariantTestBase} from "test/invariants/InvariantTestBase.sol";
import {SharesRoles} from "test/invariants/handlers/SharesRoles.sol";

/// @title SharesAndIssuanceInvariants
/// @notice Shares and issuance queue invariants, checked after every handler call
/// @dev `[XXX-n]` in assertion messages are property IDs from test/invariants/Invariants.md
contract SharesAndIssuanceInvariants is InvariantTestBase {
    using SharesRoles for Shares;

    //==================================================================================================================
    // Shares supply
    //==================================================================================================================

    /// @notice Shares' total supply equals the sum of the share balances of all tracked holders
    /// (actors, decoys, both queues and the withdrawal sink), so no shares ever sit with an untracked address
    function invariant_totalSupplyEqualsSumOfTrackedBalances() public view {
        address[] memory holders = ghosts.getTrackedHolders();

        uint256 sumOfBalances;
        for (uint256 i; i < holders.length; i++) {
            sumOfBalances += shares.balanceOf(holders[i]);
        }

        assertEq(shares.totalSupply(), sumOfBalances, "[SUP-1] totalSupply != sum of tracked balances");
    }

    /// @notice Shares' total supply equals the initial supply plus every share minted minus every share burned, so
    /// supply only changes through `mintFor` / `burnFor`
    function invariant_supplyOnlyMovesThroughMintsAndBurns() public view {
        assertEq(
            shares.totalSupply(),
            initialSupply + ghosts.minted() - ghosts.burned(),
            "[SUP-2] totalSupply != initial + minted - burned"
        );
    }

    //==================================================================================================================
    // Access control
    //==================================================================================================================

    /// @notice Shares' roles (admins, deposit handlers, redeem handlers) and pointers (owner, pending owner, fee
    /// handler, valuation handler, shares transfer validator) are exactly the ghost ones, which change only after a
    /// role or pointer change that is allowed to succeed
    function invariant_rolesAndPointersMatchGhosts() public view {
        __assertRolesMatchGhosts(InvariantGhosts.Role.Admin);
        __assertRolesMatchGhosts(InvariantGhosts.Role.DepositHandler);
        __assertRolesMatchGhosts(InvariantGhosts.Role.RedeemHandler);
        assertEq(shares.owner(), ghosts.owner(), "[ACL-2] owner changed");
        assertEq(shares.pendingOwner(), address(0), "[ACL-2] ownership transfer started");
        assertEq(shares.getFeeHandler(), ghosts.feeHandler(), "[ACL-2] fee handler changed");
        assertEq(shares.getValuationHandler(), ghosts.valuationHandler(), "[ACL-2] valuation handler changed");
        assertEq(
            shares.getSharesTransferValidator(),
            ghosts.sharesTransferValidator(),
            "[ACL-2] shares transfer validator changed"
        );
    }

    //==================================================================================================================
    // Shares asset custody
    //==================================================================================================================

    /// @notice Shares' asset balance equals every asset that came in from deposit executions, minus every asset that
    /// left (redeem payouts, fee claims, admin and privileged withdrawals), plus the assets donated straight to Shares
    function invariant_sharesAssetBalanceIsInMinusOutPlusDonated() public view {
        assertEq(
            asset.balanceOf(address(shares)),
            ghosts.sharesAssetIn() + ghosts.sharesAssetDonated() - ghosts.sharesAssetOut(),
            "[AST-1] Shares asset balance != in - out + donated"
        );
    }

    //==================================================================================================================
    // Issuance queues
    //==================================================================================================================

    /// @notice The deposit queue's asset balance equals the assets of every pending deposit request plus the
    /// assets donated straight to the queue
    function invariant_depositQueueHoldsPendingPlusDonatedAssets() public view {
        assertEq(
            asset.balanceOf(address(depositQueue)),
            ghosts.pendingAmount(InvariantGhosts.Queue.Deposit) + ghosts.donatedAmount(InvariantGhosts.Queue.Deposit),
            "[QUE-1] deposit queue asset balance != pending + donated"
        );
    }

    /// @notice The redeem queue's share balance equals the shares of every pending redeem request plus the
    /// shares donated straight to the queue
    function invariant_redeemQueueHoldsPendingPlusDonatedShares() public view {
        assertEq(
            shares.balanceOf(address(redeemQueue)),
            ghosts.pendingAmount(InvariantGhosts.Queue.Redeem) + ghosts.donatedAmount(InvariantGhosts.Queue.Redeem),
            "[QUE-2] redeem queue share balance != pending + donated"
        );
    }

    /// @notice Each queue's `lastId` equals the number of successful requests, so it grows by exactly 1 per
    /// request and no id is handed out twice
    function invariant_lastIdCountsSuccessfulRequests() public view {
        assertEq(
            depositQueue.getDepositLastId(),
            ghosts.requestCount(InvariantGhosts.Queue.Deposit),
            "[QUE-3] deposit lastId != successful requests"
        );
        assertEq(
            redeemQueue.getRedeemLastId(),
            ghosts.requestCount(InvariantGhosts.Queue.Redeem),
            "[QUE-3] redeem lastId != successful requests"
        );
    }

    /// @notice Every id up to `lastId` is either empty (executed or cancelled) or pending, with a non-zero
    /// controller and amount, exactly as it was when it was requested
    function invariant_requestIsEmptyOrUnchangedSinceRequested() public view {
        QueueRequest[] memory requests = __queueRequests();
        for (uint256 i; i < requests.length; i++) {
            QueueRequest memory request = requests[i];
            string memory id = __describe(request);

            if (request.snapshot.status == InvariantGhosts.RequestStatus.Pending) {
                assertTrue(
                    request.controller != address(0) && request.amount > 0,
                    string.concat("[QUE-4] pending request empty: ", id)
                );
                assertEq(
                    request.controller, request.snapshot.controller, string.concat("[QUE-4] controller changed: ", id)
                );
                assertEq(request.amount, request.snapshot.amount, string.concat("[QUE-4] amount changed: ", id));
                assertEq(
                    request.canCancelTime,
                    ghosts.getCanCancelTime(request.queue, request.id),
                    string.concat("[QUE-4] canCancelTime changed: ", id)
                );
            } else {
                assertTrue(
                    request.snapshot.status != InvariantGhosts.RequestStatus.None,
                    string.concat("[QUE-4] id never requested: ", id)
                );
                __assertEmpty(request, "[QUE-4] closed request not empty: ");
            }
        }
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    /// @dev Every tracked role account holds `_role` on Shares exactly when the ghosts say it does
    function __assertRolesMatchGhosts(InvariantGhosts.Role _role) private view {
        (address[] memory accounts, bool[] memory ghostHolds) = ghosts.getRoleHolders(_role);
        for (uint256 i; i < accounts.length; i++) {
            // The message is only built on a mismatch: this runs after every call
            if (shares.holds(_role, accounts[i]) == ghostHolds[i]) continue;

            assertTrue(
                false,
                string.concat("[ACL-1] ", SharesRoles.name(_role), " role differs for ", vm.toString(accounts[i]))
            );
        }
    }

    /// @dev A request id up to its queue's `lastId`, as the queue stores it, with the ghost snapshot of it
    struct QueueRequest {
        InvariantGhosts.Queue queue;
        uint256 id;
        address controller;
        /// @dev Assets for a deposit request, shares for a redeem request
        uint256 amount;
        uint40 canCancelTime;
        InvariantGhosts.RequestSnapshot snapshot;
    }

    /// @dev Every request id of both queues, deposit first
    function __queueRequests() private view returns (QueueRequest[] memory requests_) {
        uint256 depositLastId = depositQueue.getDepositLastId();
        uint256 redeemLastId = redeemQueue.getRedeemLastId();
        requests_ = new QueueRequest[](depositLastId + redeemLastId);

        for (uint256 id = 1; id <= depositLastId; id++) {
            requests_[id - 1] = __queueRequest(InvariantGhosts.Queue.Deposit, id);
        }
        for (uint256 id = 1; id <= redeemLastId; id++) {
            requests_[depositLastId + id - 1] = __queueRequest(InvariantGhosts.Queue.Redeem, id);
        }
    }

    function __queueRequest(InvariantGhosts.Queue _queue, uint256 _id)
        private
        view
        returns (QueueRequest memory request_)
    {
        request_.queue = _queue;
        request_.id = _id;
        request_.snapshot = ghosts.getRequest(_queue, _id);

        if (_queue == InvariantGhosts.Queue.Deposit) {
            ERC7540LikeDepositQueue.DepositRequestInfo memory request = depositQueue.getDepositRequest(_id);
            (request_.controller, request_.amount, request_.canCancelTime) =
            (request.controller, request.assetAmount, request.canCancelTime);
        } else {
            ERC7540LikeRedeemQueue.RedeemRequestInfo memory request = redeemQueue.getRedeemRequest(_id);
            (request_.controller, request_.amount, request_.canCancelTime) =
            (request.controller, request.sharesAmount, request.canCancelTime);
        }
    }

    /// @dev The request holds nothing on chain (deleted by its execution or cancellation)
    function __assertEmpty(QueueRequest memory _request, string memory _message) private pure {
        assertTrue(
            _request.controller == address(0) && _request.amount == 0 && _request.canCancelTime == 0,
            string.concat(_message, __describe(_request))
        );
    }

    function __describe(QueueRequest memory _request) private pure returns (string memory) {
        return string.concat(
            _request.queue == InvariantGhosts.Queue.Deposit ? "deposit " : "redeem ", vm.toString(_request.id)
        );
    }
}
