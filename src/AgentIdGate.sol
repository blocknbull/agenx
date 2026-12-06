// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IAgentGate} from "./Interfaces.sol";

/// @notice The SPACE ID Agent ID registry, as documented at docs.space.id/agent-id.
interface IAgentIdRegistry {
    /// @return the handle held by `owner`, or "" when it holds none.
    function handleOf(address owner) external view returns (string memory);
}

/// @title AgentIdGate
/// @notice Adapter between FairMint and the SPACE ID Agent ID registry.
/// BNB Smart Chain mainnet registry, from docs.space.id/agent-id:
/// 0x60B9262456dE011F7d15a54CdD8c48bAaa8B022F
contract AgentIdGate is IAgentGate {
    IAgentIdRegistry public immutable registry;

    constructor(address registry_) {
        require(registry_ != address(0), "zero registry");
        registry = IAgentIdRegistry(registry_);
    }

    /// @notice True when `account` holds an Agent ID.
    /// The docs state a reverse result is authoritative on its own.
    function hasAgentId(address account) external view returns (bool) {
        return bytes(registry.handleOf(account)).length != 0;
    }

    /// @notice The account's handle, for sites and indexers that want to show it.
    function handleOf(address account) external view returns (string memory) {
        return registry.handleOf(account);
    }
}
