// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IAgentGate} from "./Interfaces.sol";

interface ITradingToken {
    function tradingEnabled() external view returns (bool);
}

/// @title AgentDrop
/// @notice Free AGENX for campaign winners and partners, paid out of a fixed
/// pool. Each campaign ("drop") is a published list of addresses and amounts,
/// fixed on-chain as a Merkle root. A listed wallet that holds an Agent ID
/// claims its own allocation, which releases in a straight line over 30 days
/// from the drop's start. Nothing can be claimed before trading opens.
/// Allocations nobody claims within 90 days of a drop's start go back to the
/// reserve.
///
/// The owner is the 48-hour timelock, so every new list is public for two
/// days before anyone can claim from it, and the owner can never take more
/// than the pool holds.
contract AgentDrop is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant VESTING = 30 days;
    uint256 public constant CLAIM_WINDOW = 90 days;

    IERC20 public immutable token;
    IAgentGate public immutable gate;
    address public immutable reserve; // where unclaimed allocations return

    struct Drop {
        bytes32 root;
        uint64 start; // vesting starts here; claims allowed until start + CLAIM_WINDOW
        bool swept;
        uint256 total; // sum of every allocation in the list
        uint256 claimed; // sum of allocations claimed so far
    }

    struct Grant {
        uint256 amount;
        uint256 released;
    }

    Drop[] public drops;
    mapping(uint256 => mapping(address => Grant)) public grants;

    /// @notice Tokens promised to drops and not yet paid out or returned.
    uint256 public outstanding;

    event DropAdded(uint256 indexed dropId, bytes32 root, uint256 total, uint64 start);
    event Claimed(uint256 indexed dropId, address indexed account, uint256 amount);
    event Released(uint256 indexed dropId, address indexed account, uint256 amount);
    event Swept(uint256 indexed dropId, uint256 amount);

    constructor(address token_, address gate_, address reserve_, address owner_) Ownable(owner_) {
        require(token_ != address(0) && gate_ != address(0) && reserve_ != address(0), "zero address");
        token = IERC20(token_);
        gate = IAgentGate(gate_);
        reserve = reserve_;
    }

    // ----------------------------------------------------------------- owner

    /// @notice Publish a campaign list. `total` must equal the sum of the list
    /// and fit in what the pool still holds unpromised.
    function addDrop(bytes32 root, uint256 total, uint64 start) external onlyOwner returns (uint256 dropId) {
        require(root != bytes32(0), "empty root");
        require(total != 0, "zero total");
        require(start >= block.timestamp, "start in the past");
        require(total <= available(), "pool too small");
        dropId = drops.length;
        drops.push(Drop({root: root, start: start, swept: false, total: total, claimed: 0}));
        outstanding += total;
        emit DropAdded(dropId, root, total, start);
    }

    /// @notice After the claim window, return what nobody claimed. Anyone may call.
    function sweep(uint256 dropId) external nonReentrant returns (uint256 amount) {
        Drop storage d = drops[dropId];
        require(!d.swept, "already swept");
        require(block.timestamp > uint256(d.start) + CLAIM_WINDOW, "claim window open");
        d.swept = true;
        amount = d.total - d.claimed;
        outstanding -= amount;
        if (amount != 0) token.safeTransfer(reserve, amount);
        emit Swept(dropId, amount);
    }

    // ------------------------------------------------------------------ user

    /// @notice Claim your allocation in a drop and receive what has vested so far.
    function claim(uint256 dropId, uint256 amount, bytes32[] calldata proof)
        external
        nonReentrant
        returns (uint256 paid)
    {
        Drop storage d = drops[dropId];
        require(ITradingToken(address(token)).tradingEnabled(), "trading not open");
        require(!d.swept && block.timestamp <= uint256(d.start) + CLAIM_WINDOW, "claim window closed");
        require(gate.hasAgentId(msg.sender), "no agent id");
        Grant storage g = grants[dropId][msg.sender];
        require(g.amount == 0, "already claimed");
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(msg.sender, amount))));
        require(MerkleProof.verifyCalldata(proof, d.root, leaf), "not on the list");

        g.amount = amount;
        d.claimed += amount;
        emit Claimed(dropId, msg.sender, amount);
        paid = _release(dropId, msg.sender);
    }

    /// @notice Receive whatever has vested since your last release.
    function release(uint256 dropId) external nonReentrant returns (uint256 paid) {
        require(grants[dropId][msg.sender].amount != 0, "nothing claimed");
        paid = _release(dropId, msg.sender);
        require(paid != 0, "nothing vested yet");
    }

    function _release(uint256 dropId, address account) private returns (uint256 amount) {
        amount = releasable(dropId, account);
        if (amount == 0) return 0;
        grants[dropId][account].released += amount;
        outstanding -= amount;
        token.safeTransfer(account, amount);
        emit Released(dropId, account, amount);
    }

    // ----------------------------------------------------------------- views

    function dropCount() external view returns (uint256) {
        return drops.length;
    }

    /// @notice Tokens in the pool not yet promised to any drop.
    function available() public view returns (uint256) {
        return token.balanceOf(address(this)) - outstanding;
    }

    function vested(uint256 dropId, address account) public view returns (uint256) {
        Grant storage g = grants[dropId][account];
        uint256 start = drops[dropId].start;
        if (g.amount == 0 || block.timestamp <= start) return 0;
        uint256 elapsed = block.timestamp - start;
        if (elapsed >= VESTING) return g.amount;
        return (g.amount * elapsed) / VESTING;
    }

    function releasable(uint256 dropId, address account) public view returns (uint256) {
        return vested(dropId, account) - grants[dropId][account].released;
    }
}
