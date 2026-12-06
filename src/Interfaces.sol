// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IArenaToken is IERC20 {
    function burn(uint256 amount) external;
    function enableTrading() external;
    function isPair(address) external view returns (bool);
}

/// @notice Uniswap-V2-style pair (PancakeSwap V2 on BNB Chain).
interface IPair {
    function token0() external view returns (address);
    function getReserves() external view returns (uint112 r0, uint112 r1, uint32 ts);
    function mint(address to) external returns (uint256 liquidity);
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
}

/// @notice Adapter in front of the .ai Agent ID registry.
/// The production adapter must be written against the registry address and
/// ABI published in SPACE ID's own documentation; this interface keeps
/// FairMint independent of that ABI.
interface IAgentGate {
    function hasAgentId(address account) external view returns (bool);
}
