// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IArenaToken, IAgentGate} from "./Interfaces.sol";

/// @title FreeMint
/// @notice A free allocation of 50,000 AGENX (ten paid shares' worth) for each
/// of the first 500 wallets that hold an Agent ID and call `mint()` while the
/// mint is open. No USDT is taken and no approval is needed; the caller pays
/// only gas.
///
/// The contract is funded once, at deployment, with exactly 25,000,000 AGENX. It
/// has no owner and no way to send tokens anywhere except 50,000 at a time to a
/// caller that passes the checks. Whatever is left when the mint closes can
/// only be burned.
///
/// It is separate from FairMint on purpose: the paid mint, its price curve and
/// its liquidity maths are untouched by anything here.
contract FreeMint is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_AGENTS = 500;
    uint256 public constant TOKENS_PER_AGENT = 50_000e18; // the same as ten paid shares

    IArenaToken public immutable token;
    IAgentGate public immutable gate;
    uint256 public immutable startTime; // the paid mint's start
    uint256 public immutable deadline; // the paid mint's deadline

    uint256 public minted; // wallets served so far
    mapping(address => bool) public hasMinted;

    event FreeMinted(address indexed agent, uint256 number);
    event Burned(uint256 amount);

    constructor(address token_, address gate_, uint256 startTime_, uint256 deadline_) {
        require(token_ != address(0) && gate_ != address(0), "zero address");
        require(deadline_ > startTime_, "bad window");
        token = IArenaToken(token_);
        gate = IAgentGate(gate_);
        startTime = startTime_;
        deadline = deadline_;
    }

    /// @notice Free allocations still available.
    function remaining() external view returns (uint256) {
        return MAX_AGENTS - minted;
    }

    /// @notice Take your free allocation. One per Agent ID wallet, first 500 only.
    function mint() external nonReentrant {
        require(block.timestamp >= startTime, "not started");
        require(block.timestamp < deadline, "closed");
        require(minted < MAX_AGENTS, "all taken");
        require(!hasMinted[msg.sender], "already minted");
        require(gate.hasAgentId(msg.sender), "no agent id");

        hasMinted[msg.sender] = true;
        uint256 number = ++minted;

        IERC20(address(token)).safeTransfer(msg.sender, TOKENS_PER_AGENT);
        emit FreeMinted(msg.sender, number);
    }

    /// @notice After the mint closes, burn whatever nobody took. Anyone may call.
    function burnUnclaimed() external nonReentrant {
        require(block.timestamp >= deadline, "mint still open");
        uint256 amount = token.balanceOf(address(this));
        require(amount != 0, "nothing left");
        token.burn(amount);
        emit Burned(amount);
    }
}
