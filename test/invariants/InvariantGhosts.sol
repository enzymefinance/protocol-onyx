// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

/// @title InvariantGhosts
/// @notice Shared ghost state for the invariant suite: what should be true, recorded independently of the protocol
/// @dev One contract for every handler, excluded from fuzzing. Fields are grouped by area; add new ghosts next to
/// the area they belong to (and a new area section if none fits). Handlers write, invariants read.
contract InvariantGhosts {
    //==================================================================================================================
    // Actors and tracked holders
    //==================================================================================================================

    /// @dev Addresses the handlers act as (investors). Every actor is also a tracked holder.
    address[] internal actors;

    /// @dev Fixed addresses that hold fixed handler roles from `setUp` and make the privileged Shares calls. Every decoy
    /// is also a tracked holder.
    address[] internal decoys;

    /// @dev Every address that can ever hold shares. The total-supply invariant sums balances over exactly this set.
    address[] internal trackedHolders;
    mapping(address => bool) public isTrackedHolder;

    function addActor(address _actor) external {
        actors.push(_actor);
        addTrackedHolder(_actor);
    }

    function addDecoy(address _decoy) external {
        decoys.push(_decoy);
        addTrackedHolder(_decoy);
    }

    function addTrackedHolder(address _holder) public {
        if (isTrackedHolder[_holder]) return;

        isTrackedHolder[_holder] = true;
        trackedHolders.push(_holder);
    }

    function getActorsCount() external view returns (uint256) {
        return actors.length;
    }

    function getActor(uint256 _index) external view returns (address) {
        return actors[_index];
    }

    function getDecoysCount() external view returns (uint256) {
        return decoys.length;
    }

    function getDecoy(uint256 _index) external view returns (address) {
        return decoys[_index];
    }

    function getTrackedHolders() external view returns (address[] memory) {
        return trackedHolders;
    }

    //==================================================================================================================
    // Fee recipients
    //==================================================================================================================

    /// @dev The fixed pool every fee recipient setter picks from (entrance and exit fees may also pick no one). Pool
    /// members never hold shares.
    address[] internal feeRecipients;

    function addFeeRecipient(address _recipient) external {
        feeRecipients.push(_recipient);
    }

    function getFeeRecipientsCount() external view returns (uint256) {
        return feeRecipients.length;
    }

    function getFeeRecipient(uint256 _index) external view returns (address) {
        return feeRecipients[_index];
    }

    function getFeeRecipients() external view returns (address[] memory) {
        return feeRecipients;
    }

    //==================================================================================================================
    // Fee ledger
    //==================================================================================================================

    /// @dev Per fee recipient: the value of every fee settled to them, as the FeeHandler's `*FeeSettled` events report
    /// it (a fee settled to no one is burned and not counted)
    mapping(address recipient => uint256) public settled;
    /// @dev Per fee recipient: the value of every successful fee claim made on their behalf
    mapping(address recipient => uint256) public claimed;

    function recordFeeSettled(address _recipient, uint256 _value) external {
        settled[_recipient] += _value;
    }

    function recordFeeClaim(address _recipient, uint256 _value) external {
        claimed[_recipient] += _value;
    }

    //==================================================================================================================
    // Shares supply
    //==================================================================================================================

    /// @dev Total shares that should have been minted through `Shares.mintFor`: the net shares the deposit queue
    /// handler expects each executed request to mint, the amounts privileged mints and mint handler batch inputs ask
    /// for, and the net shares the sync issuance handler expects each sync deposit to mint
    uint256 public minted;
    /// @dev Total shares that should have been burned through `Shares.burnFor`: the gross shares of executed redeem
    /// requests, the amounts privileged burns and burn handler batch inputs ask for, and the gross shares of sync
    /// redemptions
    uint256 public burned;

    function recordMint(uint256 _sharesAmount) external {
        minted += _sharesAmount;
    }

    function recordBurn(uint256 _sharesAmount) external {
        burned += _sharesAmount;
    }

    //==================================================================================================================
    // Shares asset
    //==================================================================================================================

    /// @dev Assets that came into Shares from deposit executions (the executed requests' assets as requested) and sync
    /// deposits (the assets as deposited)
    uint256 public sharesAssetIn;
    /// @dev Assets that should have left Shares: the payouts the redeem queue handler expects, fee claims, admin and
    /// privileged withdrawals, and the payouts the sync issuance handler expects for sync redemptions
    uint256 public sharesAssetOut;
    /// @dev Assets sent straight to Shares outside any flow
    uint256 public sharesAssetDonated;

    function recordSharesAssetIn(uint256 _amount) external {
        sharesAssetIn += _amount;
    }

    function recordSharesAssetOut(uint256 _amount) external {
        sharesAssetOut += _amount;
    }

    function recordSharesAssetDonation(uint256 _amount) external {
        sharesAssetDonated += _amount;
    }

    //==================================================================================================================
    // Issuance queues
    //==================================================================================================================

    /// @dev Key for every per-queue ghost, so the deposit and redeem queues share one shape
    enum Queue {
        Deposit,
        Redeem
    }

    /// @dev Only guards the handlers' bookkeeping: an id is recorded once and closed (executed or cancelled) once
    enum RequestStatus {
        None,
        Pending,
        Closed
    }

    /// @dev What a request looked like when it was made, plus what has happened to it since
    struct RequestSnapshot {
        address controller;
        /// @dev Assets for a deposit request, shares for a redeem request
        uint256 amount;
        /// @dev When the controller may cancel it: the request time plus the minimum request duration the admin had set
        /// then
        uint40 canCancelTime;
        RequestStatus status;
    }

    /// @dev Per queue: assets (deposit) or shares (redeem) held for requests still pending
    mapping(Queue => uint256) public pendingAmount;
    /// @dev Per queue: assets (deposit) or shares (redeem) sent straight to the queue outside any flow
    mapping(Queue => uint256) public donatedAmount;
    /// @dev Per queue: the minimum request duration the admin last set (the protocol default is 0)
    mapping(Queue => uint24) public minRequestDuration;

    mapping(Queue => mapping(uint256 requestId => RequestSnapshot)) internal requests;

    function getRequest(Queue _queue, uint256 _requestId) external view returns (RequestSnapshot memory) {
        return requests[_queue][_requestId];
    }

    function setMinRequestDuration(Queue _queue, uint24 _duration) external {
        minRequestDuration[_queue] = _duration;
    }

    function recordDonation(Queue _queue, uint256 _amount) external {
        donatedAmount[_queue] += _amount;
    }

    /// @dev Records a new pending request at the current time, with the ghost duration (not read from chain)
    function recordRequest(Queue _queue, uint256 _requestId, address _controller, uint256 _amount) external {
        RequestSnapshot storage request = requests[_queue][_requestId];
        require(request.status == RequestStatus.None, "InvariantGhosts: request id reused");

        requests[_queue][_requestId] = RequestSnapshot({
            controller: _controller,
            amount: _amount,
            canCancelTime: uint40(block.timestamp) + minRequestDuration[_queue],
            status: RequestStatus.Pending
        });
        pendingAmount[_queue] += _amount;
    }

    /// @dev Records that a pending request was executed or cancelled. Handlers only close ids they hold as pending, so
    /// closing anything else is a handler bookkeeping bug, not a protocol one; it reverts.
    function recordRequestClosed(Queue _queue, uint256 _requestId) external {
        RequestSnapshot storage request = requests[_queue][_requestId];
        require(
            request.status == RequestStatus.Pending,
            string.concat("InvariantGhosts: closing a request that is not pending: ", Strings.toString(_requestId))
        );

        request.status = RequestStatus.Closed;
        pendingAmount[_queue] -= request.amount;
    }

    //==================================================================================================================
    // Coverage: calls and skips per action
    //==================================================================================================================

    /// @dev Every action a handler exposes, registered at deploy time so an action that is never called still shows
    string[] internal actions;
    mapping(bytes32 => bool) internal isActionRegistered;

    /// @dev Times the action was entered (skipped or not)
    mapping(string action => uint256) public calls;
    /// @dev Times the action returned early, per reason
    mapping(string action => mapping(string reason => uint256)) public skips;
    /// @dev Times the action returned early, all reasons together
    mapping(string action => uint256) public skipsTotal;
    /// @dev Distinct skip reasons seen per action, in first-seen order (for the coverage table)
    mapping(string action => string[]) internal skipReasons;

    function registerAction(string calldata _action) external {
        bytes32 key = keccak256(bytes(_action));
        if (isActionRegistered[key]) return;

        isActionRegistered[key] = true;
        actions.push(_action);
    }

    function recordCall(string calldata _action) external {
        calls[_action]++;
    }

    function recordSkip(string calldata _action, string calldata _reason) external {
        if (skips[_action][_reason] == 0) skipReasons[_action].push(_reason);

        skips[_action][_reason]++;
        skipsTotal[_action]++;
    }

    function getActions() external view returns (string[] memory) {
        return actions;
    }

    function getSkipReasons(string calldata _action) external view returns (string[] memory) {
        return skipReasons[_action];
    }

    /// @dev Calls of the action that completed without skipping (not to be confused with the fuzzer's runs)
    function getCompletedCalls(string calldata _action) external view returns (uint256) {
        return calls[_action] - skipsTotal[_action];
    }
}
