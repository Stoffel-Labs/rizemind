// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC5267} from "@openzeppelin-contracts-5.2.0/interfaces/IERC5267.sol";

/// @title IMPCCoordinator
/// @notice Interface for MPC coordinators that integrate with Swarm training lifecycle
/// @dev Implementations should coordinate privacy-preserving computation during federated learning rounds
interface IMPCCoordinator is IERC5267 {
    /// @notice Phases of MPC computation lifecycle
    /// @dev Maps to Stoffel's Round enum but provides a Swarm-friendly view
    enum MPCPhase {
        /// @notice No MPC computation active
        Idle,
        /// @notice MPC nodes generating preprocessing material (input masks)
        Preprocessing,
        /// @notice Clients submitting masked inputs
        InputCollection,
        /// @notice Off-chain MPC computation in progress
        Computation,
        /// @notice Results being collected and distributed
        OutputCollection,
        /// @notice MPC round completed
        Completed
    }

    /// @notice Emitted when an MPC round is started
    /// @param roundId The swarm training round ID
    /// @param programHash Hash of the MPC program to execute
    event MPCRoundStarted(uint256 indexed roundId, bytes32 programHash);

    /// @notice Emitted when MPC phase transitions
    /// @param roundId The swarm training round ID
    /// @param previousPhase The phase transitioning from
    /// @param newPhase The phase transitioning to
    event MPCPhaseChanged(uint256 indexed roundId, MPCPhase previousPhase, MPCPhase newPhase);

    /// @notice Emitted when an MPC round completes
    /// @param roundId The swarm training round ID
    /// @param resultHash Hash of the computation result
    event MPCRoundCompleted(uint256 indexed roundId, bytes32 resultHash);

    /// @notice Get the current MPC phase for a round
    /// @param roundId The swarm training round ID
    /// @return The current MPC phase
    function getMPCPhase(uint256 roundId) external view returns (MPCPhase);

    /// @notice Start an MPC round for privacy-preserving computation
    /// @param roundId The swarm training round ID
    /// @param programHash Hash of the MPC program to execute
    /// @dev Should only be callable by the swarm aggregator
    function startMPCRound(uint256 roundId, bytes32 programHash) external;

    /// @notice Check if MPC computation is complete for a round
    /// @param roundId The swarm training round ID
    /// @return True if MPC computation is complete
    function isMPCComplete(uint256 roundId) external view returns (bool);

    /// @notice Get the MPC computation result for a round
    /// @param roundId The swarm training round ID
    /// @return The computation result bytes
    /// @dev Should revert if computation is not complete
    function getMPCResult(uint256 roundId) external view returns (bytes memory);

    /// @notice Transition MPC to input collection phase
    /// @param roundId The swarm training round ID
    /// @dev Called after preprocessing completes
    function transitionToInputCollection(uint256 roundId) external;

    /// @notice Trigger the off-chain MPC computation
    /// @param roundId The swarm training round ID
    /// @dev Called after sufficient inputs have been collected
    function triggerComputation(uint256 roundId) external;

    /// @notice Finalize the MPC round with outputs
    /// @param roundId The swarm training round ID
    /// @param result The computation result
    function finalizeRound(uint256 roundId, bytes calldata result) external;
}

/// @notice Event emitted when MPC coordinator is updated in SwarmCore
event MPCCoordinatorUpdated(address indexed previousCoordinator, address indexed newCoordinator);
