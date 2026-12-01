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

    /// @dev Fixed addresses the admin grants and revokes roles to and from, and that try every privileged call.
    /// Every decoy is also a tracked holder.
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
    // Roles and component pointers
    //==================================================================================================================

    /// @dev The per-account roles Shares keeps (the owner is a pointer, below)
    enum Role {
        Admin,
        DepositHandler,
        RedeemHandler
    }

    /// @dev Every account whose roles the invariants compare with Shares
    address[] internal roleAccounts;
    mapping(address => bool) internal isRoleAccount;

    /// @dev Who should hold each role, updated only after a role change that is allowed to succeed
    mapping(Role => mapping(address => bool)) public hasRole;

    /// @dev The owner, fee handler, valuation handler and shares transfer validator Shares should point at. Fixed for
    /// the whole run: setters may only re-set the current value.
    address public owner;
    address public feeHandler;
    address public valuationHandler;
    address public sharesTransferValidator;

    function trackRoleAccount(address _account) public {
        if (isRoleAccount[_account]) return;

        isRoleAccount[_account] = true;
        roleAccounts.push(_account);
    }

    function setRole(Role _role, address _account, bool _holds) external {
        trackRoleAccount(_account);
        hasRole[_role][_account] = _holds;
    }

    function setPointers(
        address _owner,
        address _feeHandler,
        address _valuationHandler,
        address _sharesTransferValidator
    ) external {
        owner = _owner;
        feeHandler = _feeHandler;
        valuationHandler = _valuationHandler;
        sharesTransferValidator = _sharesTransferValidator;
    }

    /// @dev Every tracked role account and whether it should hold `_role`, in one call
    function getRoleHolders(Role _role) external view returns (address[] memory accounts_, bool[] memory holds_) {
        accounts_ = roleAccounts;
        holds_ = new bool[](accounts_.length);
        for (uint256 i; i < accounts_.length; i++) {
            holds_[i] = hasRole[_role][accounts_[i]];
        }
    }

    /// @dev Whether the account may call Shares' admin-or-owner functions
    function isAdminOrOwner(address _account) public view returns (bool) {
        return _account == owner || hasRole[Role.Admin][_account];
    }

    //==================================================================================================================
    // Shares supply
    //==================================================================================================================

    /// @dev Total shares minted through `Shares.mintFor`, as reported by the minting flow
    uint256 public minted;
    /// @dev Total shares burned through `Shares.burnFor`, as reported by the burning flow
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

    /// @dev Assets that came into Shares from deposit executions (the executed requests' assets as requested)
    uint256 public sharesAssetIn;
    /// @dev Assets that left Shares: redeem payouts, fee claims and admin withdrawals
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

    enum RequestStatus {
        None,
        Pending,
        Executed,
        Cancelled
    }

    /// @dev What a request looked like when it was made, plus what has happened to it since
    struct RequestSnapshot {
        address controller;
        /// @dev Assets for a deposit request, shares for a redeem request
        uint256 amount;
        uint40 requestedAt;
        /// @dev The minimum request duration the admin had set when the request was made
        uint24 durationAtRequest;
        RequestStatus status;
    }

    /// @dev Per queue: assets (deposit) or shares (redeem) held for requests still pending
    mapping(Queue => uint256) public pendingAmount;
    /// @dev Per queue: assets (deposit) or shares (redeem) sent straight to the queue outside any flow
    mapping(Queue => uint256) public donatedAmount;
    /// @dev Per queue: number of successful requests
    mapping(Queue => uint256) public requestCount;
    /// @dev Per queue: the minimum request duration the admin last set (the protocol default is 0)
    mapping(Queue => uint24) public minRequestDuration;

    mapping(Queue => mapping(uint256 requestId => RequestSnapshot)) internal requests;

    function getRequest(Queue _queue, uint256 _requestId) external view returns (RequestSnapshot memory) {
        return requests[_queue][_requestId];
    }

    /// @dev When the request's controller may cancel it: the request time plus the duration fixed at request time
    function getCanCancelTime(Queue _queue, uint256 _requestId) external view returns (uint40) {
        RequestSnapshot storage request = requests[_queue][_requestId];
        return request.requestedAt + request.durationAtRequest;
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
            requestedAt: uint40(block.timestamp),
            durationAtRequest: minRequestDuration[_queue],
            status: RequestStatus.Pending
        });
        requestCount[_queue]++;
        pendingAmount[_queue] += _amount;
    }

    function recordRequestExecuted(Queue _queue, uint256 _requestId) external {
        __closeRequest(_queue, _requestId, RequestStatus.Executed);
    }

    function recordRequestCancelled(Queue _queue, uint256 _requestId) external {
        __closeRequest(_queue, _requestId, RequestStatus.Cancelled);
    }

    /// @dev Handlers only close ids they hold as pending, so closing anything else is a handler bookkeeping bug, not a
    /// protocol one; it reverts. Whether the protocol lets a request close twice is checked by the handlers' attempts
    /// to execute or cancel an already-processed id.
    function __closeRequest(Queue _queue, uint256 _requestId, RequestStatus _status) private {
        RequestSnapshot storage request = requests[_queue][_requestId];
        require(
            request.status == RequestStatus.Pending,
            string.concat("InvariantGhosts: closing a request that is not pending: ", Strings.toString(_requestId))
        );

        request.status = _status;
        pendingAmount[_queue] -= request.amount;
    }

    //==================================================================================================================
    // Run mode
    //==================================================================================================================

    /// @dev Whether this run seeds an inflated vault (see `HandlerBase._isInflationRun()`), once a handler decided it
    bool public isInflationRun;
    bool public isInflationRunDecided;

    function decideInflationRun(bool _inflationRun) external {
        require(!isInflationRunDecided, "InvariantGhosts: inflation run already decided");

        isInflationRunDecided = true;
        isInflationRun = _inflationRun;
    }

    //==================================================================================================================
    // Coverage: calls, skips and invalid calls per action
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
    /// @dev Deliberately invalid calls made inside the action (asserted to revert), per kind. Not skips.
    mapping(string action => mapping(string kind => uint256)) public invalidAttempts;
    /// @dev Every invalid-call kind each action can attempt, registered at deploy time (in registration order) so a
    /// kind that is never attempted still shows
    mapping(string action => string[]) internal invalidAttemptKinds;
    mapping(bytes32 actionAndKind => bool) internal isInvalidAttemptKindRegistered;

    function registerAction(string calldata _action) external {
        bytes32 key = keccak256(bytes(_action));
        if (isActionRegistered[key]) return;

        isActionRegistered[key] = true;
        actions.push(_action);
    }

    /// @dev Registers `_kind` as an invalid call `_action` can attempt. The action must be registered first.
    function registerInvalidAttemptKind(string calldata _action, string calldata _kind) external {
        require(
            isActionRegistered[keccak256(bytes(_action))],
            string.concat("InvariantGhosts: invalid-call kind for an unregistered action: ", _action)
        );
        bytes32 key = __actionAndKindKey(_action, _kind);
        if (isInvalidAttemptKindRegistered[key]) return;

        isInvalidAttemptKindRegistered[key] = true;
        invalidAttemptKinds[_action].push(_kind);
    }

    function recordCall(string calldata _action) external {
        calls[_action]++;
    }

    function recordSkip(string calldata _action, string calldata _reason) external {
        if (skips[_action][_reason] == 0) skipReasons[_action].push(_reason);

        skips[_action][_reason]++;
        skipsTotal[_action]++;
    }

    /// @dev Recording a kind not registered for the action is a handler bookkeeping bug (the coverage table would not
    /// list it before it runs), so it reverts
    function recordInvalidAttempt(string calldata _action, string calldata _kind) external {
        require(
            isInvalidAttemptKindRegistered[__actionAndKindKey(_action, _kind)],
            string.concat("InvariantGhosts: unregistered invalid-call kind: ", _action, " / ", _kind)
        );

        invalidAttempts[_action][_kind]++;
    }

    function getActions() external view returns (string[] memory) {
        return actions;
    }

    function getSkipReasons(string calldata _action) external view returns (string[] memory) {
        return skipReasons[_action];
    }

    /// @dev Every invalid-call kind registered for the action, attempted or not
    function getInvalidAttemptKinds(string calldata _action) external view returns (string[] memory) {
        return invalidAttemptKinds[_action];
    }

    /// @dev Calls of the action that completed without skipping (not to be confused with the fuzzer's runs)
    function getCompletedCalls(string calldata _action) external view returns (uint256) {
        return calls[_action] - skipsTotal[_action];
    }

    function __actionAndKindKey(string calldata _action, string calldata _kind) private pure returns (bytes32) {
        return keccak256(abi.encode(_action, _kind));
    }
}
