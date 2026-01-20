// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {StoffelCoordinator} from "@stoffel/StoffelCoordinator.sol";

/// @title SwarmMPCCoordinator
/// @notice Concrete implementation of StoffelCoordinator for Swarm federated learning
/// @dev Extends StoffelCoordinator to provide Swarm-specific implementations of the
///      abstract MPC lifecycle methods. Coordinates privacy-preserving evaluation
///      during training rounds.
contract SwarmMPCCoordinator is StoffelCoordinator {
    /// @notice Mapping from swarm round ID to MPC computation results
    mapping(uint256 => bytes) private _roundResults;

    /// @notice Mapping from swarm round ID to whether computation is complete
    mapping(uint256 => bool) private _roundComplete;

    /// @notice Mapping from swarm round ID to the program hash used
    mapping(uint256 => bytes32) private _roundProgramHash;

    /// @notice The current swarm round ID being processed
    uint256 public currentSwarmRound;

    /// @notice Number of input masks to allocate per round
    uint256 public inputMasksPerRound;

    /// @notice Emitted when preprocessing is started for a swarm round
    /// @param swarmRoundId The swarm training round ID
    /// @param numInputMasks Number of input masks initialized
    event SwarmPreprocessingStarted(uint256 indexed swarmRoundId, uint256 numInputMasks);

    /// @notice Emitted when input gathering begins for a swarm round
    /// @param swarmRoundId The swarm training round ID
    event SwarmInputGatheringStarted(uint256 indexed swarmRoundId);

    /// @notice Emitted when MPC computation is initiated for a swarm round
    /// @param swarmRoundId The swarm training round ID
    /// @param programHash The program hash for this computation
    event SwarmComputationInitiated(uint256 indexed swarmRoundId, bytes32 programHash);

    /// @notice Emitted when outputs are published for a swarm round
    /// @param swarmRoundId The swarm training round ID
    /// @param resultHash Hash of the published result
    event SwarmOutputsPublished(uint256 indexed swarmRoundId, bytes32 resultHash);

    /// @notice Error thrown when trying to operate on wrong round
    error WrongSwarmRound(uint256 expected, uint256 actual);

    /// @notice Error thrown when round is not complete
    error RoundNotComplete(uint256 roundId);

    /// @notice Error thrown when round is already complete
    error RoundAlreadyComplete(uint256 roundId);

    /// @param stoffelProgramHash Default program hash for MPC computations
    /// @param n Total number of MPC parties
    /// @param t Fault tolerance threshold
    /// @param designatedParty Address with designated party privileges
    /// @param initialMPCNodes Array of MPC node addresses
    /// @param _inputMasksPerRound Number of input masks to allocate per round
    constructor(
        bytes32 stoffelProgramHash,
        uint256 n,
        uint256 t,
        address designatedParty,
        address[] memory initialMPCNodes,
        uint256 _inputMasksPerRound
    ) StoffelCoordinator(stoffelProgramHash, n, t, designatedParty, initialMPCNodes) {
        inputMasksPerRound = _inputMasksPerRound;
    }

    /// @notice Initialize a new swarm round for MPC processing
    /// @param swarmRoundId The swarm training round ID
    /// @param programHash The program hash for this round's computation
    /// @dev Can only be called when coordinator is in PreprocessingRound
    function initializeSwarmRound(uint256 swarmRoundId, bytes32 programHash) external onlyDesignatedParty {
        if (_roundComplete[swarmRoundId]) {
            revert RoundAlreadyComplete(swarmRoundId);
        }
        currentSwarmRound = swarmRoundId;
        _roundProgramHash[swarmRoundId] = programHash;

        // Reset to preprocessing round for new swarm round
        _goToRound(Round.PreprocessingRound);
    }

    /// @notice Start preprocessing for the current swarm round
    /// @dev Initializes input mask buffer for trainers/evaluators
    ///      Called at the start of evaluator registration phase
    function startPreprocessing()
        external
        override
        onlyDesignatedParty
        atRound(Round.PreprocessingRound)
    {
        // Initialize input mask buffer for this round
        // The buffer size is based on expected number of trainers/evaluators
        this.initialzeInputMaskBuffer(inputMasksPerRound);

        emit PreprocessingRoundExecuted(msg.sender, block.timestamp);
        emit SwarmPreprocessingStarted(currentSwarmRound, inputMasksPerRound);

        _nextRound();
    }

    /// @notice Transition to input gathering phase
    /// @dev Allows clients to reserve input mask indices and submit masked inputs
    function gatherInputs()
        external
        override
        onlyDesignatedParty
        atRound(Round.ClientInputMaskReservationRound)
    {
        emit ClientInputMaskReversationEvent(msg.sender, block.timestamp);
        emit SwarmInputGatheringStarted(currentSwarmRound);

        _nextRound();
    }

    /// @notice Initiate the off-chain MPC computation
    /// @dev Called after sufficient masked inputs have been collected
    ///      MPC nodes listen for the event to begin computation
    function initiateMPCComputation()
        external
        override
        onlyDesignatedParty
        atRound(Round.CollectingClientInputRound)
    {
        bytes32 programHash = _roundProgramHash[currentSwarmRound];

        emit MPCTaskExecuted(programHash, msg.sender, block.timestamp);
        emit SwarmComputationInitiated(currentSwarmRound, programHash);

        // Move through the intermediate rounds to MPCTaskExecutionRound
        _goToRound(Round.MPCTaskExecutionRound);
    }

    /// @notice Publish the results of MPC computation
    /// @dev Called after MPC nodes complete off-chain computation
    ///      Stores results and marks round as complete
    function publishOutputs()
        external
        override
        onlyDesignatedParty
        atRound(Round.MPCTaskExecutionRound)
    {
        // Results are set via setRoundResult before calling publishOutputs
        // This function finalizes the round

        bytes32 resultHash = keccak256(_roundResults[currentSwarmRound]);
        emit SwarmOutputsPublished(currentSwarmRound, resultHash);

        _goToRound(Round.ClientOutputCollectionRound);
    }

    /// @notice Set the computation result for a swarm round
    /// @param swarmRoundId The swarm training round ID
    /// @param result The computation result bytes
    /// @dev Called by designated party after off-chain MPC completes
    function setRoundResult(uint256 swarmRoundId, bytes calldata result)
        external
        onlyDesignatedParty
    {
        if (swarmRoundId != currentSwarmRound) {
            revert WrongSwarmRound(currentSwarmRound, swarmRoundId);
        }
        _roundResults[swarmRoundId] = result;
    }

    /// @notice Mark a swarm round as complete
    /// @param swarmRoundId The swarm training round ID
    /// @dev Called after results are published and outputs collected
    function finalizeSwarmRound(uint256 swarmRoundId)
        external
        onlyDesignatedParty
    {
        if (swarmRoundId != currentSwarmRound) {
            revert WrongSwarmRound(currentSwarmRound, swarmRoundId);
        }
        _roundComplete[swarmRoundId] = true;
    }

    /// @notice Get the current Stoffel round
    /// @return The current Round enum value
    function getCurrentRound() external view returns (Round) {
        return round;
    }

    /// @notice Check if a swarm round's MPC computation is complete
    /// @param swarmRoundId The swarm training round ID
    /// @return True if computation is complete
    function isRoundComplete(uint256 swarmRoundId) external view returns (bool) {
        return _roundComplete[swarmRoundId];
    }

    /// @notice Get the computation result for a swarm round
    /// @param swarmRoundId The swarm training round ID
    /// @return The computation result bytes
    function getRoundResult(uint256 swarmRoundId) external view returns (bytes memory) {
        if (!_roundComplete[swarmRoundId]) {
            revert RoundNotComplete(swarmRoundId);
        }
        return _roundResults[swarmRoundId];
    }

    /// @notice Get the program hash for a swarm round
    /// @param swarmRoundId The swarm training round ID
    /// @return The program hash used for the round
    function getRoundProgramHash(uint256 swarmRoundId) external view returns (bytes32) {
        return _roundProgramHash[swarmRoundId];
    }

    /// @notice Update the number of input masks per round
    /// @param _inputMasksPerRound New value for input masks per round
    function setInputMasksPerRound(uint256 _inputMasksPerRound) external onlyOwner {
        inputMasksPerRound = _inputMasksPerRound;
    }
}
