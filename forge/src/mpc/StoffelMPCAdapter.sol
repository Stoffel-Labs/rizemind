// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC165} from "@openzeppelin-contracts-5.2.0/utils/introspection/IERC165.sol";
import {IERC5267} from "@openzeppelin-contracts-5.2.0/interfaces/IERC5267.sol";
import {EIP712} from "@openzeppelin-contracts-5.2.0/utils/cryptography/EIP712.sol";
import {IMPCCoordinator, MPCCoordinatorUpdated} from "./types.sol";
import {SwarmMPCCoordinator} from "./SwarmMPCCoordinator.sol";
import {StoffelCoordinator} from "@stoffel/StoffelCoordinator.sol";

/// @title StoffelMPCAdapter
/// @notice Adapter that wraps SwarmMPCCoordinator to implement IMPCCoordinator interface
/// @dev This adapter bridges between Stoffel's Round-based state machine and
///      rizemind's pluggable component system. It translates Stoffel rounds to
///      IMPCCoordinator phases and provides a consistent interface for SwarmCore.
contract StoffelMPCAdapter is IMPCCoordinator, EIP712, IERC165 {
    /// @notice The underlying SwarmMPCCoordinator instance
    SwarmMPCCoordinator public immutable coordinator;

    /// @notice Address authorized to trigger MPC operations (typically the swarm aggregator)
    address public aggregator;

    /// @notice Mapping from round ID to stored results (for completed rounds)
    mapping(uint256 => bytes) private _results;

    /// @notice Emitted when the aggregator is updated
    event AggregatorUpdated(address indexed previousAggregator, address indexed newAggregator);

    /// @notice Error thrown when caller is not the aggregator
    error NotAggregator();

    /// @notice Error thrown when MPC round is not in expected phase
    error InvalidMPCPhase(uint256 roundId, MPCPhase expected, MPCPhase actual);

    /// @notice Error thrown when trying to get result of incomplete round
    error MPCNotComplete(uint256 roundId);

    /// @notice Error thrown when result is empty
    error EmptyResult();

    /// @notice Modifier restricting access to the aggregator
    modifier onlyAggregator() {
        if (msg.sender != aggregator) {
            revert NotAggregator();
        }
        _;
    }

    /// @param _coordinator The SwarmMPCCoordinator to wrap
    /// @param _aggregator The initial aggregator address
    constructor(
        address _coordinator,
        address _aggregator
    ) EIP712("StoffelMPCAdapter", "1.0.0") {
        coordinator = SwarmMPCCoordinator(_coordinator);
        aggregator = _aggregator;
    }

    /// @notice Get the current MPC phase for a round
    /// @param roundId The swarm training round ID
    /// @return The current MPC phase mapped from Stoffel's Round
    function getMPCPhase(uint256 roundId) external view override returns (MPCPhase) {
        // Check if this round is complete
        if (coordinator.isRoundComplete(roundId)) {
            return MPCPhase.Completed;
        }

        // Check if this is not the current round
        if (coordinator.currentSwarmRound() != roundId) {
            return MPCPhase.Idle;
        }

        // Map Stoffel Round to MPCPhase
        StoffelCoordinator.Round stoffelRound = coordinator.getCurrentRound();

        if (stoffelRound == StoffelCoordinator.Round.PreprocessingRound) {
            return MPCPhase.Preprocessing;
        } else if (
            stoffelRound == StoffelCoordinator.Round.ClientInputMaskReservationRound ||
            stoffelRound == StoffelCoordinator.Round.CollectingClientInputRound ||
            stoffelRound == StoffelCoordinator.Round.ClientInputsCollectionEndRound
        ) {
            return MPCPhase.InputCollection;
        } else if (
            stoffelRound == StoffelCoordinator.Round.MPCTaskExecutionRound ||
            stoffelRound == StoffelCoordinator.Round.MPCTaskExecutionEndRound
        ) {
            return MPCPhase.Computation;
        } else if (stoffelRound == StoffelCoordinator.Round.ClientOutputCollectionRound) {
            return MPCPhase.OutputCollection;
        }

        return MPCPhase.Idle;
    }

    /// @notice Start an MPC round for privacy-preserving computation
    /// @param roundId The swarm training round ID
    /// @param programHash Hash of the MPC program to execute
    function startMPCRound(uint256 roundId, bytes32 programHash) external override onlyAggregator {
        // Initialize the round in the coordinator
        coordinator.initializeSwarmRound(roundId, programHash);

        // Start preprocessing
        coordinator.startPreprocessing();

        emit MPCRoundStarted(roundId, programHash);
        emit MPCPhaseChanged(roundId, MPCPhase.Idle, MPCPhase.Preprocessing);
    }

    /// @notice Check if MPC computation is complete for a round
    /// @param roundId The swarm training round ID
    /// @return True if MPC computation is complete
    function isMPCComplete(uint256 roundId) external view override returns (bool) {
        return coordinator.isRoundComplete(roundId);
    }

    /// @notice Get the MPC computation result for a round
    /// @param roundId The swarm training round ID
    /// @return The computation result bytes
    function getMPCResult(uint256 roundId) external view override returns (bytes memory) {
        if (!coordinator.isRoundComplete(roundId)) {
            revert MPCNotComplete(roundId);
        }
        return coordinator.getRoundResult(roundId);
    }

    /// @notice Transition MPC to input collection phase (CollectingClientInputRound)
    /// @param roundId The swarm training round ID
    /// @dev Can be called from either Preprocessing (PreprocessingRound) or early InputCollection
    ///      (ClientInputMaskReservationRound). Both transition to CollectingClientInputRound.
    function transitionToInputCollection(uint256 roundId) external override onlyAggregator {
        _requireCurrentRound(roundId);

        MPCPhase currentPhase = this.getMPCPhase(roundId);
        // Accept both Preprocessing and InputCollection (ClientInputMaskReservationRound)
        // since startMPCRound already moves through preprocessing
        if (currentPhase != MPCPhase.Preprocessing && currentPhase != MPCPhase.InputCollection) {
            revert InvalidMPCPhase(roundId, MPCPhase.InputCollection, currentPhase);
        }

        coordinator.gatherInputs();

        emit MPCPhaseChanged(roundId, currentPhase, MPCPhase.InputCollection);
    }

    /// @notice Trigger the off-chain MPC computation
    /// @param roundId The swarm training round ID
    function triggerComputation(uint256 roundId) external override onlyAggregator {
        _requireCurrentRound(roundId);

        MPCPhase currentPhase = this.getMPCPhase(roundId);
        if (currentPhase != MPCPhase.InputCollection) {
            revert InvalidMPCPhase(roundId, MPCPhase.InputCollection, currentPhase);
        }

        coordinator.initiateMPCComputation();

        emit MPCPhaseChanged(roundId, MPCPhase.InputCollection, MPCPhase.Computation);
    }

    /// @notice Finalize the MPC round with outputs
    /// @param roundId The swarm training round ID
    /// @param result The computation result
    function finalizeRound(uint256 roundId, bytes calldata result) external override onlyAggregator {
        _requireCurrentRound(roundId);

        if (result.length == 0) {
            revert EmptyResult();
        }

        // Store the result in the coordinator
        coordinator.setRoundResult(roundId, result);

        // Publish outputs
        coordinator.publishOutputs();

        // Mark round as complete
        coordinator.finalizeSwarmRound(roundId);

        bytes32 resultHash = keccak256(result);
        emit MPCRoundCompleted(roundId, resultHash);
        emit MPCPhaseChanged(roundId, MPCPhase.Computation, MPCPhase.Completed);
    }

    /// @notice Update the aggregator address
    /// @param newAggregator The new aggregator address
    function setAggregator(address newAggregator) external onlyAggregator {
        address previousAggregator = aggregator;
        aggregator = newAggregator;
        emit AggregatorUpdated(previousAggregator, newAggregator);
    }

    /// @notice Get the underlying coordinator address
    /// @return The SwarmMPCCoordinator address
    function getCoordinator() external view returns (address) {
        return address(coordinator);
    }

    /// @notice Check if an address supports a given interface
    /// @param interfaceId The interface identifier to check
    /// @return True if the interface is supported
    function supportsInterface(bytes4 interfaceId) public view virtual override returns (bool) {
        return
            interfaceId == type(IMPCCoordinator).interfaceId ||
            interfaceId == type(IERC165).interfaceId;
    }

    /// @notice Internal function to verify the round is current
    /// @param roundId The round ID to check
    function _requireCurrentRound(uint256 roundId) internal view {
        if (coordinator.currentSwarmRound() != roundId) {
            revert InvalidMPCPhase(roundId, MPCPhase.Idle, this.getMPCPhase(roundId));
        }
    }

    /// @inheritdoc EIP712
    function eip712Domain()
        public
        view
        override(EIP712, IERC5267)
        returns (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        )
    {
        return super.eip712Domain();
    }
}
