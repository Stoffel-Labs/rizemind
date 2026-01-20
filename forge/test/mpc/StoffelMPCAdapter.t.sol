// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {StoffelMPCAdapter} from "@rizemind-contracts/mpc/StoffelMPCAdapter.sol";
import {SwarmMPCCoordinator} from "@rizemind-contracts/mpc/SwarmMPCCoordinator.sol";
import {IMPCCoordinator} from "@rizemind-contracts/mpc/types.sol";
import {IERC165} from "@openzeppelin-contracts-5.2.0/utils/introspection/IERC165.sol";

contract StoffelMPCAdapterTest is Test {
    StoffelMPCAdapter public adapter;
    SwarmMPCCoordinator public coordinator;

    address public aggregator = makeAddr("aggregator");
    address public designatedParty = makeAddr("designatedParty");
    address public mpcNode1 = makeAddr("mpcNode1");
    address public mpcNode2 = makeAddr("mpcNode2");
    address public mpcNode3 = makeAddr("mpcNode3");
    address public mpcNode4 = makeAddr("mpcNode4");

    bytes32 public constant DEFAULT_PROGRAM_HASH = keccak256("test-program");
    uint256 public constant N_PARTIES = 4;
    uint256 public constant THRESHOLD = 1;
    uint256 public constant INPUT_MASKS_PER_ROUND = 10;

    function setUp() public {
        // Create MPC nodes array
        address[] memory mpcNodes = new address[](4);
        mpcNodes[0] = mpcNode1;
        mpcNodes[1] = mpcNode2;
        mpcNodes[2] = mpcNode3;
        mpcNodes[3] = mpcNode4;

        // Deploy coordinator
        coordinator = new SwarmMPCCoordinator(
            DEFAULT_PROGRAM_HASH,
            N_PARTIES,
            THRESHOLD,
            designatedParty,
            mpcNodes,
            INPUT_MASKS_PER_ROUND
        );

        // Deploy adapter
        adapter = new StoffelMPCAdapter(address(coordinator), aggregator);
    }

    function test_supportsInterface() public view {
        assertTrue(adapter.supportsInterface(type(IMPCCoordinator).interfaceId));
        assertTrue(adapter.supportsInterface(type(IERC165).interfaceId));
    }

    function test_getCoordinator() public view {
        assertEq(adapter.getCoordinator(), address(coordinator));
    }

    function test_aggregator() public view {
        assertEq(adapter.aggregator(), aggregator);
    }

    function test_getMPCPhase_idle() public view {
        // Initially, round 0 should be idle since it's not the current round
        IMPCCoordinator.MPCPhase phase = adapter.getMPCPhase(1);
        assertEq(uint256(phase), uint256(IMPCCoordinator.MPCPhase.Idle));
    }

    function test_isMPCComplete_false() public view {
        assertFalse(adapter.isMPCComplete(1));
    }

    function test_startMPCRound_onlyAggregator() public {
        vm.expectRevert(StoffelMPCAdapter.NotAggregator.selector);
        vm.prank(mpcNode1);
        adapter.startMPCRound(1, DEFAULT_PROGRAM_HASH);
    }

    function test_getMPCResult_revert_notComplete() public {
        vm.expectRevert(abi.encodeWithSelector(StoffelMPCAdapter.MPCNotComplete.selector, 1));
        adapter.getMPCResult(1);
    }

    function test_setAggregator() public {
        address newAggregator = makeAddr("newAggregator");

        vm.prank(aggregator);
        adapter.setAggregator(newAggregator);

        assertEq(adapter.aggregator(), newAggregator);
    }

    function test_setAggregator_onlyAggregator() public {
        vm.expectRevert(StoffelMPCAdapter.NotAggregator.selector);
        vm.prank(mpcNode1);
        adapter.setAggregator(mpcNode1);
    }

    function test_eip712Domain() public view {
        (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            ,

        ) = adapter.eip712Domain();

        assertEq(name, "StoffelMPCAdapter");
        assertEq(version, "1.0.0");
        assertEq(chainId, block.chainid);
        assertEq(verifyingContract, address(adapter));
        assertEq(fields, hex"0f");  // EIP712 default fields
    }
}
