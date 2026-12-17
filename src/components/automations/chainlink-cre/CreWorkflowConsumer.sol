// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ComponentHelpersMixin} from "src/components/utils/ComponentHelpersMixin.sol";
import {LimitedAccessLimitedCallForwarder} from "src/components/roles/LimitedAccessLimitedCallForwarder.sol";
import {OpenAccessLimitedCallForwarder} from "src/components/roles/OpenAccessLimitedCallForwarder.sol";
import {IBytes32List} from "src/infra/lists/bytes32-list/IBytes32List.sol";
import {StorageHelpersLib} from "src/utils/StorageHelpersLib.sol";
import {IReceiver} from "./IReceiver.sol";

/// @title CreWorkflowConsumer Contract
/// @author Enzyme Foundation <security@enzyme.finance>
/// @notice A contract that receives and processes Chainlink Runtime Environment (CRE) reports
/// @dev The workflow ID, workflow name and workflow owner checks serve as defense-in-depth against accidents (e.g., a
/// misconfigured workflow registration) or off-chain compromises (e.g., if the workflow owner's off-chain registration
/// credentials were compromised, the on-chain checks would still block unauthorized workflows from executing).
///
/// Workflow authorization is delegated to a workflow ID list: a report is accepted only if its workflow ID is in the
/// list. The list is chosen at deployment and cannot be changed; the list's auth manages its contents.
/// - Enzyme-managed: the consumer uses Enzyme's per-chain list, so a release or a revocation is one list update per
///   chain, whatever the number of consumers.
/// - Client-controlled: the consumer uses a Shares-owned list, so the vault's admins approve every release.
/// Switching lists means deploying a new consumer with the other list, having the vault's admin add it as a user of the
/// same forwarder and remove the old one, and pointing the workflow at the new consumer.
///
/// The workflow owner is fixed (immutable) and independent of the list: the list chooses which releases are accepted,
/// while the owner check ensures they are Enzyme's workflows. Changing it requires a new implementation.
contract CreWorkflowConsumer is IReceiver, ComponentHelpersMixin {
    //==================================================================================================================
    // Types
    //==================================================================================================================

    /// @notice The report payload decoded from a Chainlink workflow report
    /// @param nonce A sequential nonce supplied by the workflow; it must equal the previous nonce + 1
    /// Gaps are rejected, so no report can be skipped (replay and strict ordering protection)
    /// @param expiresAt The unix timestamp after which the report is no longer executable
    /// @param chainId The chain ID the report is intended for
    /// @param consumer The consumer the report is intended for
    /// @param calls The calls to forward for execution
    struct Report {
        uint256 nonce;
        uint256 expiresAt;
        uint256 chainId;
        address consumer;
        OpenAccessLimitedCallForwarder.Call[] calls;
    }

    //==================================================================================================================
    // Immutables
    //==================================================================================================================

    address public immutable ALLOWED_WORKFLOW_OWNER;
    address public immutable CHAINLINK_KEYSTONE_FORWARDER;

    //==================================================================================================================
    // Storage
    //==================================================================================================================

    bytes32 public constant CRE_WORKFLOW_CONSUMER_STORAGE_LOCATION =
        0x0e3fe8355c10db856bcbccfa41da7cfb4d5b6dd681a069e0ed1b68eddbef9600;
    string public constant CRE_WORKFLOW_CONSUMER_STORAGE_LOCATION_ID = "CreWorkflowConsumer";

    /// @custom:storage-location erc7201:enzyme.CreWorkflowConsumer
    /// @dev This layout is incompatible with the earlier consumer that shares this namespace, so existing consumer
    /// beacons must never be upgraded to this implementation; deploy it through a new factory instead
    /// @param workflowIdList The list of allowed workflow IDs; the list's auth manages its contents
    /// @param allowedWorkflowName The allowed workflow name
    /// @param limitedAccessLimitedCallForwarder The forwarder contract for executing calls
    /// @param lastNonce The nonce of the most recently accepted report; reports must carry a nonce exactly
    /// one greater (sequential; replay and strict ordering protection)
    struct CreWorkflowConsumerStorage {
        IBytes32List workflowIdList;
        bytes10 allowedWorkflowName;
        LimitedAccessLimitedCallForwarder limitedAccessLimitedCallForwarder;
        uint256 lastNonce;
    }

    function __getCreWorkflowConsumerStorage() internal pure returns (CreWorkflowConsumerStorage storage $) {
        bytes32 location = CRE_WORKFLOW_CONSUMER_STORAGE_LOCATION;
        assembly {
            $.slot := location
        }
    }

    //==================================================================================================================
    // Events
    //==================================================================================================================

    event AllowedWorkflowNameSet(bytes10 allowedWorkflowName);

    event LimitedAccessLimitedCallForwarderSet(LimitedAccessLimitedCallForwarder limitedAccessLimitedCallForwarder);

    event LastNonceSet(uint256 lastNonce);

    event WorkflowIdListSet(IBytes32List workflowIdList);

    //==================================================================================================================
    // Errors
    //==================================================================================================================

    error CreWorkflowConsumer__Init__AlreadyInitialized();

    error CreWorkflowConsumer__Init__EmptyLimitedAccessLimitedCallForwarder();

    error CreWorkflowConsumer__Init__EmptyWorkflowIdList();

    error CreWorkflowConsumer__OnReport__InvalidOnReportSender();

    error CreWorkflowConsumer__OnReport__InvalidWorkflowId();

    error CreWorkflowConsumer__OnReport__InvalidWorkflowName();

    error CreWorkflowConsumer__OnReport__InvalidWorkflowOwner();

    error CreWorkflowConsumer__OnReport__InvalidChainId();

    error CreWorkflowConsumer__OnReport__InvalidConsumer();

    error CreWorkflowConsumer__OnReport__ReportExpired();

    error CreWorkflowConsumer__OnReport__InvalidNonce();

    //==================================================================================================================
    // Constructor
    //==================================================================================================================

    constructor(address _chainlinkKeystoneForwarder, address _allowedWorkflowOwner) {
        StorageHelpersLib.verifyErc7201LocationForId({
            _location: CRE_WORKFLOW_CONSUMER_STORAGE_LOCATION, _id: CRE_WORKFLOW_CONSUMER_STORAGE_LOCATION_ID
        });
        CHAINLINK_KEYSTONE_FORWARDER = _chainlinkKeystoneForwarder;
        ALLOWED_WORKFLOW_OWNER = _allowedWorkflowOwner;
    }

    //==================================================================================================================
    // Initialize
    //==================================================================================================================

    /// @notice Initializes the contract with the allowed workflow name, forwarder and workflow ID list
    /// @param _allowedWorkflowName The workflow name to allow
    /// @param _limitedAccessLimitedCallForwarder The forwarder contract to use
    /// @param _workflowIdList The list of allowed workflow IDs; the list's auth manages its contents
    /// @dev Unprotected, so it must run atomically with proxy deployment
    function init(
        bytes10 _allowedWorkflowName,
        LimitedAccessLimitedCallForwarder _limitedAccessLimitedCallForwarder,
        IBytes32List _workflowIdList
    ) external {
        require(!__isInitialized(), CreWorkflowConsumer__Init__AlreadyInitialized());
        require(
            address(_limitedAccessLimitedCallForwarder) != address(0),
            CreWorkflowConsumer__Init__EmptyLimitedAccessLimitedCallForwarder()
        );
        require(address(_workflowIdList) != address(0), CreWorkflowConsumer__Init__EmptyWorkflowIdList());

        CreWorkflowConsumerStorage storage $ = __getCreWorkflowConsumerStorage();
        $.allowedWorkflowName = _allowedWorkflowName;
        $.limitedAccessLimitedCallForwarder = _limitedAccessLimitedCallForwarder;
        $.workflowIdList = _workflowIdList;

        emit WorkflowIdListSet(_workflowIdList);
        emit AllowedWorkflowNameSet(_allowedWorkflowName);
        emit LimitedAccessLimitedCallForwarderSet(_limitedAccessLimitedCallForwarder);
    }

    function __isInitialized() internal view returns (bool) {
        return address(getLimitedAccessLimitedCallForwarder()) != address(0);
    }

    //==================================================================================================================
    // Workflow execution
    //==================================================================================================================

    /// @notice Receives and processes a report from the Chainlink workflow
    /// @param _metadata The metadata containing workflow ID, name, and owner
    /// @param _report The ABI-encoded `Report` struct (nonce, expiresAt, chainId, consumer, calls)
    function onReport(bytes calldata _metadata, bytes calldata _report) external {
        require(msg.sender == CHAINLINK_KEYSTONE_FORWARDER, CreWorkflowConsumer__OnReport__InvalidOnReportSender());

        (bytes32 workflowId, bytes10 workflowName, address workflowOwner) = __decodeMetadata(_metadata);

        require(isAllowedWorkflowId(workflowId), CreWorkflowConsumer__OnReport__InvalidWorkflowId());
        require(workflowName == getAllowedWorkflowName(), CreWorkflowConsumer__OnReport__InvalidWorkflowName());
        require(workflowOwner == ALLOWED_WORKFLOW_OWNER, CreWorkflowConsumer__OnReport__InvalidWorkflowOwner());

        Report memory report = abi.decode(_report, (Report));

        require(report.chainId == block.chainid, CreWorkflowConsumer__OnReport__InvalidChainId());
        require(report.consumer == address(this), CreWorkflowConsumer__OnReport__InvalidConsumer());

        require(block.timestamp <= report.expiresAt, CreWorkflowConsumer__OnReport__ReportExpired());

        require(report.nonce == getLastNonce() + 1, CreWorkflowConsumer__OnReport__InvalidNonce());
        __getCreWorkflowConsumerStorage().lastNonce = report.nonce;
        emit LastNonceSet(report.nonce);

        getLimitedAccessLimitedCallForwarder().executeCalls({_calls: report.calls});
    }

    /// @notice Checks if the contract supports a given interface
    /// @param _interfaceId The interface ID to check
    /// @return supported_ True if the interface is supported
    function supportsInterface(bytes4 _interfaceId) public pure virtual override returns (bool supported_) {
        return _interfaceId == type(IReceiver).interfaceId || _interfaceId == type(IERC165).interfaceId;
    }

    //==================================================================================================================
    // Helper functions
    //==================================================================================================================

    /// @dev Decodes the metadata from a Chainlink workflow report
    function __decodeMetadata(bytes memory _metadata)
        private
        pure
        returns (bytes32 workflowId_, bytes10 workflowName_, address workflowOwner_)
    {
        // Metadata structure:
        // - First 32 bytes: length of the byte array (standard for dynamic bytes)
        // - Offset 32, size 32: workflow_id (bytes32)
        // - Offset 64, size 10: workflow_name (bytes10)
        // - Offset 74, size 20: workflow_owner (address)
        assembly {
            workflowId_ := mload(add(_metadata, 32))
            workflowName_ := mload(add(_metadata, 64))
            workflowOwner_ := shr(mul(12, 8), mload(add(_metadata, 74)))
        }
    }

    //==================================================================================================================
    // State getters
    //==================================================================================================================

    function getAllowedWorkflowName() public view returns (bytes10 allowedWorkflowName_) {
        return __getCreWorkflowConsumerStorage().allowedWorkflowName;
    }

    function getLimitedAccessLimitedCallForwarder()
        public
        view
        returns (LimitedAccessLimitedCallForwarder limitedAccessLimitedCallForwarder_)
    {
        return __getCreWorkflowConsumerStorage().limitedAccessLimitedCallForwarder;
    }

    function getLastNonce() public view returns (uint256 lastNonce_) {
        return __getCreWorkflowConsumerStorage().lastNonce;
    }

    function getWorkflowIdList() public view returns (IBytes32List workflowIdList_) {
        return __getCreWorkflowConsumerStorage().workflowIdList;
    }

    function isAllowedWorkflowId(bytes32 _workflowId) public view returns (bool isAllowed_) {
        return getWorkflowIdList().isInList(_workflowId);
    }
}
