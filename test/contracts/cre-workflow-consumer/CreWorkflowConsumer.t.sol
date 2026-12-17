// SPDX-License-Identifier: BUSL-1.1

/*
    This file is part of the Onyx Protocol.

    (c) Enzyme Foundation <foundation@enzyme.finance>

    For the full license information, please view the LICENSE
    file that was distributed with this source code.
*/

pragma solidity 0.8.28;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IReceiver} from "src/components/automations/chainlink-cre/IReceiver.sol";
import {CreWorkflowConsumer} from "src/components/automations/chainlink-cre/CreWorkflowConsumer.sol";
import {LimitedAccessLimitedCallForwarder} from "src/components/roles/LimitedAccessLimitedCallForwarder.sol";
import {OpenAccessLimitedCallForwarder} from "src/components/roles/OpenAccessLimitedCallForwarder.sol";
import {IBytes32List} from "src/infra/lists/bytes32-list/IBytes32List.sol";
import {OwnableBytes32List} from "src/infra/lists/bytes32-list/OwnableBytes32List.sol";
import {Shares} from "src/shares/Shares.sol";

import {CreWorkflowConsumerHarness} from "test/harnesses/CreWorkflowConsumerHarness.sol";
import {LimitedAccessLimitedCallForwarderHarness} from "test/harnesses/LimitedAccessLimitedCallForwarderHarness.sol";
import {TestHelpers} from "test/utils/TestHelpers.sol";

contract CreWorkflowConsumerTest is TestHelpers {
    bytes32 constant ALLOWED_WORKFLOW_ID = keccak256("workflowId");
    bytes10 constant ALLOWED_WORKFLOW_NAME = bytes10("workflow");

    address chainlinkKeystoneForwarder = makeAddr("chainlinkKeystoneForwarder");
    address allowedWorkflowOwner = makeAddr("allowedWorkflowOwner");
    address workflowIdListOwner = makeAddr("workflowIdListOwner");
    address randomUser = makeAddr("randomUser");

    Shares shares;
    address sharesOwner;

    CreWorkflowConsumerHarness workflowConsumer;
    LimitedAccessLimitedCallForwarderHarness limitedAccessForwarder;
    OwnableBytes32List workflowIdList;
    CallTarget callTarget;

    // Set by the `givenTheContractIsNotInitialized` modifier
    CreWorkflowConsumerHarness uninitializedWorkflowConsumer;

    function setUp() public {
        vm.warp(1_700_000_000);

        shares = createShares();
        sharesOwner = shares.owner();

        limitedAccessForwarder = new LimitedAccessLimitedCallForwarderHarness({_shares: address(shares)});

        workflowIdList = new OwnableBytes32List();
        workflowIdList.init({_owner: workflowIdListOwner});
        vm.prank(workflowIdListOwner);
        workflowIdList.addToList(__items(ALLOWED_WORKFLOW_ID));

        workflowConsumer = __deployWorkflowConsumer();
        workflowConsumer.init({
            _allowedWorkflowName: ALLOWED_WORKFLOW_NAME,
            _limitedAccessLimitedCallForwarder: limitedAccessForwarder,
            _workflowIdList: workflowIdList
        });

        // Allow the consumer to forward calls to the call target
        callTarget = new CallTarget();
        vm.startPrank(sharesOwner);
        limitedAccessForwarder.addUser(address(workflowConsumer));
        limitedAccessForwarder.addCall({_target: address(callTarget), _selector: CallTarget.foo.selector});
        vm.stopPrank();
    }

    //==================================================================================================================
    // Helpers
    //==================================================================================================================

    function __deployWorkflowConsumer() internal returns (CreWorkflowConsumerHarness workflowConsumer_) {
        return new CreWorkflowConsumerHarness({
            _shares: address(shares),
            _chainlinkKeystoneForwarder: chainlinkKeystoneForwarder,
            _allowedWorkflowOwner: allowedWorkflowOwner
        });
    }

    function __items(bytes32 _item) internal pure returns (bytes32[] memory items_) {
        items_ = new bytes32[](1);
        items_[0] = _item;
    }

    function __encodeMetadata(bytes32 _workflowId, bytes10 _workflowName, address _workflowOwner)
        internal
        pure
        returns (bytes memory metadata_)
    {
        // Metadata structure:
        // - Offset 0, size 32: workflow_id (bytes32)
        // - Offset 32, size 10: workflow_name (bytes10)
        // - Offset 42, size 20: workflow_owner (address)
        return abi.encodePacked(_workflowId, _workflowName, _workflowOwner);
    }

    function __validMetadata() internal view returns (bytes memory metadata_) {
        return __encodeMetadata(ALLOWED_WORKFLOW_ID, ALLOWED_WORKFLOW_NAME, allowedWorkflowOwner);
    }

    function __encodeReport(
        uint256 _nonce,
        uint256 _expiresAt,
        uint256 _chainId,
        address _consumer,
        OpenAccessLimitedCallForwarder.Call[] memory _calls
    ) internal pure returns (bytes memory report_) {
        return abi.encode(
            CreWorkflowConsumer.Report({
                nonce: _nonce, expiresAt: _expiresAt, chainId: _chainId, consumer: _consumer, calls: _calls
            })
        );
    }

    /// @dev A report that passes every check when sent as the first report (no calls)
    function __validReport(uint256 _nonce) internal view returns (bytes memory report_) {
        return __encodeReport({
            _nonce: _nonce,
            _expiresAt: block.timestamp + 1,
            _chainId: block.chainid,
            _consumer: address(workflowConsumer),
            _calls: new OpenAccessLimitedCallForwarder.Call[](0)
        });
    }

    function __fooCalls(uint256 _value) internal view returns (OpenAccessLimitedCallForwarder.Call[] memory calls_) {
        calls_ = new OpenAccessLimitedCallForwarder.Call[](1);
        calls_[0] = OpenAccessLimitedCallForwarder.Call({
            target: address(callTarget), data: abi.encodeWithSelector(CallTarget.foo.selector, _value), value: 0
        });
    }

    function __onReport(bytes memory _metadata, bytes memory _report) internal {
        vm.prank(chainlinkKeystoneForwarder);
        workflowConsumer.onReport(_metadata, _report);
    }

    function __expectOnReportRevert(bytes4 _selector, bytes memory _metadata, bytes memory _report) internal {
        vm.expectRevert({revertData: _selector, reverter: address(workflowConsumer)});

        __onReport(_metadata, _report);
    }

    //==================================================================================================================
    // Tests
    //==================================================================================================================

    function test_WhenDeploying() external view {
        // It should set the CHAINLINK_KEYSTONE_FORWARDER.
        assertEq(
            workflowConsumer.CHAINLINK_KEYSTONE_FORWARDER(),
            chainlinkKeystoneForwarder,
            "CHAINLINK_KEYSTONE_FORWARDER mismatch"
        );
        // It should set the ALLOWED_WORKFLOW_OWNER.
        assertEq(workflowConsumer.ALLOWED_WORKFLOW_OWNER(), allowedWorkflowOwner, "ALLOWED_WORKFLOW_OWNER mismatch");
    }

    modifier whenCallingInit() {
        _;
    }

    function test_GivenTheContractIsAlreadyInitialized() external whenCallingInit {
        // It should revert with {CreWorkflowConsumer__Init__AlreadyInitialized}.
        vm.expectRevert({
            revertData: CreWorkflowConsumer.CreWorkflowConsumer__Init__AlreadyInitialized.selector,
            reverter: address(workflowConsumer)
        });

        workflowConsumer.init({
            _allowedWorkflowName: bytes10("newName"),
            _limitedAccessLimitedCallForwarder: limitedAccessForwarder,
            _workflowIdList: workflowIdList
        });
    }

    modifier givenTheContractIsNotInitialized() {
        uninitializedWorkflowConsumer = __deployWorkflowConsumer();
        _;
    }

    function test_WhenTheForwarderIsTheZeroAddress() external whenCallingInit givenTheContractIsNotInitialized {
        // It should revert with {CreWorkflowConsumer__Init__EmptyLimitedAccessLimitedCallForwarder}.
        vm.expectRevert({
            revertData: CreWorkflowConsumer.CreWorkflowConsumer__Init__EmptyLimitedAccessLimitedCallForwarder.selector,
            reverter: address(uninitializedWorkflowConsumer)
        });

        uninitializedWorkflowConsumer.init({
            _allowedWorkflowName: ALLOWED_WORKFLOW_NAME,
            _limitedAccessLimitedCallForwarder: LimitedAccessLimitedCallForwarder(address(0)),
            _workflowIdList: workflowIdList
        });
    }

    modifier whenTheForwarderIsNotTheZeroAddress() {
        _;
    }

    function test_WhenTheWorkflowIDListIsTheZeroAddress()
        external
        whenCallingInit
        givenTheContractIsNotInitialized
        whenTheForwarderIsNotTheZeroAddress
    {
        // It should revert with {CreWorkflowConsumer__Init__EmptyWorkflowIdList}.
        vm.expectRevert({
            revertData: CreWorkflowConsumer.CreWorkflowConsumer__Init__EmptyWorkflowIdList.selector,
            reverter: address(uninitializedWorkflowConsumer)
        });

        uninitializedWorkflowConsumer.init({
            _allowedWorkflowName: ALLOWED_WORKFLOW_NAME,
            _limitedAccessLimitedCallForwarder: limitedAccessForwarder,
            _workflowIdList: IBytes32List(address(0))
        });
    }

    function test_WhenTheWorkflowIDListIsNotTheZeroAddress()
        external
        whenCallingInit
        givenTheContractIsNotInitialized
        whenTheForwarderIsNotTheZeroAddress
    {
        // It should emit a {WorkflowIdListSet} event.
        vm.expectEmit(address(uninitializedWorkflowConsumer));
        emit CreWorkflowConsumer.WorkflowIdListSet({workflowIdList: workflowIdList});

        // It should emit an {AllowedWorkflowNameSet} event.
        vm.expectEmit(address(uninitializedWorkflowConsumer));
        emit CreWorkflowConsumer.AllowedWorkflowNameSet({allowedWorkflowName: ALLOWED_WORKFLOW_NAME});

        // It should emit a {LimitedAccessLimitedCallForwarderSet} event.
        vm.expectEmit(address(uninitializedWorkflowConsumer));
        emit CreWorkflowConsumer.LimitedAccessLimitedCallForwarderSet({
            limitedAccessLimitedCallForwarder: limitedAccessForwarder
        });

        uninitializedWorkflowConsumer.init({
            _allowedWorkflowName: ALLOWED_WORKFLOW_NAME,
            _limitedAccessLimitedCallForwarder: limitedAccessForwarder,
            _workflowIdList: workflowIdList
        });

        // It should set the allowed workflow name.
        assertEq(
            uninitializedWorkflowConsumer.getAllowedWorkflowName(),
            ALLOWED_WORKFLOW_NAME,
            "allowed workflow name not set"
        );
        // It should set the forwarder.
        assertEq(
            address(uninitializedWorkflowConsumer.getLimitedAccessLimitedCallForwarder()),
            address(limitedAccessForwarder),
            "forwarder not set"
        );
        // It should set the workflow ID list.
        assertEq(
            address(uninitializedWorkflowConsumer.getWorkflowIdList()),
            address(workflowIdList),
            "workflow ID list not set"
        );
    }

    modifier whenCallingOnReport() {
        _;
    }

    function test_WhenTheCallerIsNotTheChainlinkKeystoneForwarder() external whenCallingOnReport {
        // It should revert with {CreWorkflowConsumer__OnReport__InvalidOnReportSender}.
        vm.expectRevert({
            revertData: CreWorkflowConsumer.CreWorkflowConsumer__OnReport__InvalidOnReportSender.selector,
            reverter: address(workflowConsumer)
        });

        vm.prank(randomUser);
        workflowConsumer.onReport(__validMetadata(), __validReport(1));
    }

    modifier whenTheCallerIsTheChainlinkKeystoneForwarder() {
        _;
    }

    function test_GivenTheWorkflowIDIsNotInTheWorkflowIDList()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
    {
        // It should revert with {CreWorkflowConsumer__OnReport__InvalidWorkflowId}.
        __expectOnReportRevert({
            _selector: CreWorkflowConsumer.CreWorkflowConsumer__OnReport__InvalidWorkflowId.selector,
            _metadata: __encodeMetadata(keccak256("unknownWorkflowId"), ALLOWED_WORKFLOW_NAME, allowedWorkflowOwner),
            _report: __validReport(1)
        });
    }

    modifier givenTheWorkflowIDIsInTheWorkflowIDList() {
        _;
    }

    function test_WhenTheWorkflowNameIsNotTheAllowedWorkflowName()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
    {
        // It should revert with {CreWorkflowConsumer__OnReport__InvalidWorkflowName}.
        __expectOnReportRevert({
            _selector: CreWorkflowConsumer.CreWorkflowConsumer__OnReport__InvalidWorkflowName.selector,
            _metadata: __encodeMetadata(ALLOWED_WORKFLOW_ID, bytes10("wrongName"), allowedWorkflowOwner),
            _report: __validReport(1)
        });
    }

    modifier whenTheWorkflowNameIsTheAllowedWorkflowName() {
        _;
    }

    function test_WhenTheWorkflowOwnerIsNotTheAllowedWorkflowOwner()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
        whenTheWorkflowNameIsTheAllowedWorkflowName
    {
        // It should revert with {CreWorkflowConsumer__OnReport__InvalidWorkflowOwner}.
        __expectOnReportRevert({
            _selector: CreWorkflowConsumer.CreWorkflowConsumer__OnReport__InvalidWorkflowOwner.selector,
            _metadata: __encodeMetadata(ALLOWED_WORKFLOW_ID, ALLOWED_WORKFLOW_NAME, makeAddr("wrongWorkflowOwner")),
            _report: __validReport(1)
        });
    }

    modifier whenTheWorkflowOwnerIsTheAllowedWorkflowOwner() {
        _;
    }

    function test_WhenTheReportChainIDIsNotTheCurrentChainID()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
        whenTheWorkflowNameIsTheAllowedWorkflowName
        whenTheWorkflowOwnerIsTheAllowedWorkflowOwner
    {
        // It should revert with {CreWorkflowConsumer__OnReport__InvalidChainId}.
        __expectOnReportRevert({
            _selector: CreWorkflowConsumer.CreWorkflowConsumer__OnReport__InvalidChainId.selector,
            _metadata: __validMetadata(),
            _report: __encodeReport({
                _nonce: 1,
                _expiresAt: block.timestamp + 1,
                _chainId: block.chainid + 1,
                _consumer: address(workflowConsumer),
                _calls: new OpenAccessLimitedCallForwarder.Call[](0)
            })
        });
    }

    modifier whenTheReportChainIDIsTheCurrentChainID() {
        _;
    }

    function test_WhenTheReportConsumerIsNotThisContract()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
        whenTheWorkflowNameIsTheAllowedWorkflowName
        whenTheWorkflowOwnerIsTheAllowedWorkflowOwner
        whenTheReportChainIDIsTheCurrentChainID
    {
        // It should revert with {CreWorkflowConsumer__OnReport__InvalidConsumer}.
        __expectOnReportRevert({
            _selector: CreWorkflowConsumer.CreWorkflowConsumer__OnReport__InvalidConsumer.selector,
            _metadata: __validMetadata(),
            _report: __encodeReport({
                _nonce: 1,
                _expiresAt: block.timestamp + 1,
                _chainId: block.chainid,
                _consumer: makeAddr("otherConsumer"),
                _calls: new OpenAccessLimitedCallForwarder.Call[](0)
            })
        });
    }

    modifier whenTheReportConsumerIsThisContract() {
        _;
    }

    function test_WhenTheReportIsExpired()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
        whenTheWorkflowNameIsTheAllowedWorkflowName
        whenTheWorkflowOwnerIsTheAllowedWorkflowOwner
        whenTheReportChainIDIsTheCurrentChainID
        whenTheReportConsumerIsThisContract
    {
        // It should revert with {CreWorkflowConsumer__OnReport__ReportExpired}.
        __expectOnReportRevert({
            _selector: CreWorkflowConsumer.CreWorkflowConsumer__OnReport__ReportExpired.selector,
            _metadata: __validMetadata(),
            _report: __encodeReport({
                _nonce: 1,
                _expiresAt: block.timestamp - 1,
                _chainId: block.chainid,
                _consumer: address(workflowConsumer),
                _calls: new OpenAccessLimitedCallForwarder.Call[](0)
            })
        });
    }

    modifier whenTheReportIsNotExpired() {
        _;
    }

    function test_WhenTheNonceIsNotTheLastNoncePlusOne()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
        whenTheWorkflowNameIsTheAllowedWorkflowName
        whenTheWorkflowOwnerIsTheAllowedWorkflowOwner
        whenTheReportChainIDIsTheCurrentChainID
        whenTheReportConsumerIsThisContract
        whenTheReportIsNotExpired
    {
        // It should revert with {CreWorkflowConsumer__OnReport__InvalidNonce}.
        bytes4 selector = CreWorkflowConsumer.CreWorkflowConsumer__OnReport__InvalidNonce.selector;

        // Zero nonce against the initial last nonce (0)
        __expectOnReportRevert({_selector: selector, _metadata: __validMetadata(), _report: __validReport(0)});

        // Advance the last nonce to 1
        __onReport(__validMetadata(), __validReport(1));

        // Replay of the last nonce
        __expectOnReportRevert({_selector: selector, _metadata: __validMetadata(), _report: __validReport(1)});

        // Gap (3 when 2 is expected)
        __expectOnReportRevert({_selector: selector, _metadata: __validMetadata(), _report: __validReport(3)});
    }

    modifier whenTheNonceIsTheLastNoncePlusOne() {
        _;
    }

    function test_WhenTheNonceIsTheLastNoncePlusOne()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
        whenTheWorkflowNameIsTheAllowedWorkflowName
        whenTheWorkflowOwnerIsTheAllowedWorkflowOwner
        whenTheReportChainIDIsTheCurrentChainID
        whenTheReportConsumerIsThisContract
        whenTheReportIsNotExpired
        whenTheNonceIsTheLastNoncePlusOne
    {
        uint256 expectedValue = 42;
        bytes memory report = __encodeReport({
            _nonce: 1,
            _expiresAt: block.timestamp + 1,
            _chainId: block.chainid,
            _consumer: address(workflowConsumer),
            _calls: __fooCalls(expectedValue)
        });

        // It should emit a {LastNonceSet} event.
        vm.expectEmit(address(workflowConsumer));
        emit CreWorkflowConsumer.LastNonceSet({lastNonce: 1});

        __onReport(__validMetadata(), report);

        // It should set the last nonce.
        assertEq(workflowConsumer.getLastNonce(), 1, "last nonce not set");

        // It should execute the calls via the forwarder.
        assertEq(callTarget.value(), expectedValue, "call not executed");
        assertEq(callTarget.caller(), address(limitedAccessForwarder), "call not executed via the forwarder");
    }

    function test_WhenTheBlockTimestampEqualsExpiresAt()
        external
        whenCallingOnReport
        whenTheCallerIsTheChainlinkKeystoneForwarder
        givenTheWorkflowIDIsInTheWorkflowIDList
        whenTheWorkflowNameIsTheAllowedWorkflowName
        whenTheWorkflowOwnerIsTheAllowedWorkflowOwner
        whenTheReportChainIDIsTheCurrentChainID
        whenTheReportConsumerIsThisContract
        whenTheReportIsNotExpired
        whenTheNonceIsTheLastNoncePlusOne
    {
        // It should accept the report.
        uint256 expectedValue = 7;
        bytes memory report = __encodeReport({
            _nonce: 1,
            _expiresAt: block.timestamp,
            _chainId: block.chainid,
            _consumer: address(workflowConsumer),
            _calls: __fooCalls(expectedValue)
        });

        vm.expectEmit(address(workflowConsumer));
        emit CreWorkflowConsumer.LastNonceSet({lastNonce: 1});

        __onReport(__validMetadata(), report);

        assertEq(workflowConsumer.getLastNonce(), 1, "report at expiresAt not accepted");
        assertEq(callTarget.value(), expectedValue, "call not executed for report at expiresAt");
    }

    modifier whenCallingSupportsInterface() {
        _;
    }

    function test_WhenTheInterfaceIDIsIReceiver() external view whenCallingSupportsInterface {
        // It should return true.
        assertTrue(workflowConsumer.supportsInterface(type(IReceiver).interfaceId), "IReceiver not supported");
    }

    function test_WhenTheInterfaceIDIsIERC165() external view whenCallingSupportsInterface {
        // It should return true.
        assertTrue(workflowConsumer.supportsInterface(type(IERC165).interfaceId), "IERC165 not supported");
    }

    function test_WhenTheInterfaceIDIsUnsupported() external view whenCallingSupportsInterface {
        // It should return false.
        assertFalse(
            workflowConsumer.supportsInterface(bytes4(keccak256("unsupported"))),
            "unsupported interface incorrectly supported"
        );
    }

    modifier whenCallingIsAllowedWorkflowId() {
        _;
    }

    function test_GivenTheWorkflowIDIsNotInTheWorkflowIDList_WhenCallingIsAllowedWorkflowId()
        external
        view
        whenCallingIsAllowedWorkflowId
    {
        // It should return false.
        assertFalse(workflowConsumer.isAllowedWorkflowId(keccak256("unknownWorkflowId")), "unknown ID allowed");
    }

    function test_GivenTheWorkflowIDIsInTheWorkflowIDList() external view whenCallingIsAllowedWorkflowId {
        // It should return true.
        assertTrue(workflowConsumer.isAllowedWorkflowId(ALLOWED_WORKFLOW_ID), "listed ID not allowed");
    }
}

contract CallTarget {
    uint256 public value;
    address public caller;

    function foo(uint256 _value) external {
        value = _value;
        caller = msg.sender;
    }
}
