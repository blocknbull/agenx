// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice Stand-in for the Agent ID registry, used ONLY on a local fork for
/// real-wallet testing (site/dev-fork.sh with TEST_WALLET). Its code replaces
/// the registry's code on that local node so a test account can hold a handle.
/// Storage lives at a hashed slot so it cannot collide with the real
/// registry's storage, which stays in place underneath.
contract LocalRegistry {
    struct Data {
        mapping(address => string) handles;
        mapping(bytes32 => address) owners;
    }

    function _data() private pure returns (Data storage d) {
        bytes32 slot = keccak256("agenx.local-registry");
        assembly {
            d.slot := slot
        }
    }

    function set(address owner, string calldata handle) external {
        Data storage d = _data();
        d.handles[owner] = handle;
        d.owners[keccak256(bytes(handle))] = owner;
    }

    function handleOf(address owner) external view returns (string memory) {
        return _data().handles[owner];
    }

    function ownerOfHandle(string calldata handle) external view returns (address) {
        return _data().owners[keccak256(bytes(handle))];
    }
}
