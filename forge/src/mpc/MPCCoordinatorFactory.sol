// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {AccessControl} from "@openzeppelin-contracts-5.2.0/access/AccessControl.sol";
import {Create2} from "@openzeppelin-contracts-5.2.0/utils/Create2.sol";
import {StoffelMPCAdapter} from "./StoffelMPCAdapter.sol";
import {SwarmMPCCoordinator} from "./SwarmMPCCoordinator.sol";

/// @title MPCCoordinatorFactory
/// @notice Factory contract for deploying MPC coordinator instances
/// @dev Supports multiple coordinator types via registered implementations
contract MPCCoordinatorFactory is AccessControl {
    /// @notice Identifier for the default Stoffel MPC adapter
    bytes32 public constant STOFFEL_ADAPTER_ID = keccak256("STOFFEL_ADAPTER");

    /// @notice Mapping from coordinator type ID to implementation address
    mapping(bytes32 => address) private _implementations;

    /// @notice Emitted when a new MPC coordinator is created
    event MPCCoordinatorCreated(
        bytes32 indexed typeId,
        address indexed coordinator,
        address indexed creator
    );

    /// @notice Emitted when an implementation is registered
    event ImplementationRegistered(bytes32 indexed typeId, address indexed implementation);

    /// @notice Error thrown when implementation is not registered
    error ImplementationNotRegistered(bytes32 typeId);

    /// @notice Error thrown when implementation address is invalid
    error InvalidImplementation();

    constructor() {
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
    }

    /// @notice Register an MPC coordinator implementation
    /// @param typeId The identifier for this coordinator type
    /// @param implementation The implementation address
    function registerImplementation(bytes32 typeId, address implementation) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (implementation == address(0)) {
            revert InvalidImplementation();
        }
        _implementations[typeId] = implementation;
        emit ImplementationRegistered(typeId, implementation);
    }

    /// @notice Create a new MPC coordinator instance
    /// @param typeId The coordinator type to deploy
    /// @param salt Salt for CREATE2 deployment
    /// @param initData Initialization data for the coordinator
    /// @return The address of the deployed coordinator
    function createMPCCoordinator(
        bytes32 typeId,
        bytes32 salt,
        bytes memory initData
    ) external returns (address) {
        if (_implementations[typeId] == address(0)) {
            revert ImplementationNotRegistered(typeId);
        }

        // Decode init data based on type
        if (typeId == STOFFEL_ADAPTER_ID) {
            return _createStoffelAdapter(salt, initData);
        }

        // For other types, use clone pattern (future extension point)
        revert ImplementationNotRegistered(typeId);
    }

    /// @notice Create a Stoffel MPC adapter with underlying coordinator
    /// @param salt Salt for CREATE2 deployment
    /// @param initData ABI-encoded initialization parameters
    /// @return The address of the deployed adapter
    /// @dev The adapter is granted PARTY_ROLE and DESIGNATED_PARTY_ROLE on the coordinator
    ///      so it can call Stoffel lifecycle functions. The coordinator's ownership is
    ///      transferred to the adapter for role management.
    function _createStoffelAdapter(bytes32 salt, bytes memory initData) internal returns (address) {
        // Decode init data for SwarmMPCCoordinator and StoffelMPCAdapter
        (
            bytes32 programHash,
            uint256 n,
            uint256 t,
            address designatedParty,
            address[] memory initialMPCNodes,
            uint256 inputMasksPerRound,
            address aggregator
        ) = abi.decode(initData, (bytes32, uint256, uint256, address, address[], uint256, address));

        // Deploy the underlying SwarmMPCCoordinator
        // Note: designatedParty from initData is passed for initial setup,
        // but the adapter will also be granted roles for lifecycle control
        bytes32 coordinatorSalt = keccak256(abi.encodePacked(salt, "coordinator"));
        bytes memory coordinatorBytecode = abi.encodePacked(
            type(SwarmMPCCoordinator).creationCode,
            abi.encode(programHash, n, t, designatedParty, initialMPCNodes, inputMasksPerRound)
        );
        address coordinator = Create2.deploy(0, coordinatorSalt, coordinatorBytecode);

        // Deploy the adapter wrapping the coordinator
        bytes32 adapterSalt = keccak256(abi.encodePacked(salt, "adapter"));
        bytes memory adapterBytecode = abi.encodePacked(
            type(StoffelMPCAdapter).creationCode,
            abi.encode(coordinator, aggregator)
        );
        address adapter = Create2.deploy(0, adapterSalt, adapterBytecode);

        // Grant the adapter both PARTY_ROLE and DESIGNATED_PARTY_ROLE
        // This allows the adapter to call Stoffel lifecycle functions on behalf of the aggregator
        SwarmMPCCoordinator coordinatorInstance = SwarmMPCCoordinator(coordinator);
        coordinatorInstance.grantAggregatorRoles(adapter);

        // Grant the coordinator itself PARTY_ROLE to work around Stoffel SDK's
        // isDesignatedParty check that requires msg.sender (the coordinator) to be a party
        // when called via this.isDesignatedParty() in the modifier
        coordinatorInstance.grantSelfPartyRole();

        // Transfer coordinator ownership to the adapter
        // This allows the adapter to manage roles in the future
        coordinatorInstance.transferOwnership(adapter);

        emit MPCCoordinatorCreated(STOFFEL_ADAPTER_ID, adapter, msg.sender);

        return adapter;
    }

    /// @notice Get the implementation address for a coordinator type
    /// @param typeId The coordinator type ID
    /// @return The implementation address
    function getImplementation(bytes32 typeId) external view returns (address) {
        return _implementations[typeId];
    }

    /// @notice Compute the address of a Stoffel adapter before deployment
    /// @param salt The deployment salt
    /// @param initData The initialization data
    /// @return The predicted adapter address
    function computeStoffelAdapterAddress(bytes32 salt, bytes memory initData) external view returns (address) {
        (
            bytes32 programHash,
            uint256 n,
            uint256 t,
            address designatedParty,
            address[] memory initialMPCNodes,
            uint256 inputMasksPerRound,
            address aggregator
        ) = abi.decode(initData, (bytes32, uint256, uint256, address, address[], uint256, address));

        // Compute coordinator address first
        bytes32 coordinatorSalt = keccak256(abi.encodePacked(salt, "coordinator"));
        bytes memory coordinatorBytecode = abi.encodePacked(
            type(SwarmMPCCoordinator).creationCode,
            abi.encode(programHash, n, t, designatedParty, initialMPCNodes, inputMasksPerRound)
        );
        address coordinator = Create2.computeAddress(coordinatorSalt, keccak256(coordinatorBytecode), address(this));

        // Compute adapter address
        bytes32 adapterSalt = keccak256(abi.encodePacked(salt, "adapter"));
        bytes memory adapterBytecode = abi.encodePacked(
            type(StoffelMPCAdapter).creationCode,
            abi.encode(coordinator, aggregator)
        );
        return Create2.computeAddress(adapterSalt, keccak256(adapterBytecode), address(this));
    }
}
