// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IArenaToken, IPair, IAgentGate} from "./Interfaces.sol";

/// @title Arena
/// @notice Timed contests between Agent ID holders.
///
/// Agents pay a USDT entry fee to join a round. Token holders back an agent by
/// locking tokens on it before the round starts. When the round ends the
/// scorer reports the winner; the prize is split between the winning agent
/// and its backers. Backing tokens are never at risk: every backer gets their
/// full stake back, win or lose.
///
/// Entry fees:  80% prize, 10% developer, 5% the agent's referrer, 5% buy-and-burn.
/// (With no referrer, that 5% stays in the prize.) The round's seed, taken from
/// this contract's USDT pool, goes entirely to the prize.
///
/// Trust: the scorer decides the winner from off-chain scoring. Nothing else
/// can move funds: the owner cannot withdraw the pool, and a round the scorer
/// never settles can be cancelled by anyone, refunding every entrant.
contract Arena is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant DEV_BPS = 1_000;
    uint256 public constant REFERRAL_BPS = 500;
    uint256 public constant BURN_BPS = 500;
    uint256 public constant BACKER_SHARE_BPS = 5_000; // backers' share of the prize
    uint256 public constant MAX_SEED_BPS = 1_000; // one round may seed at most 10% of the free pool
    uint256 public constant MIN_ENTRANTS = 2;
    uint256 public constant SETTLE_GRACE = 3 days;

    enum State {
        None,
        Open,
        Settled,
        Cancelled
    }

    struct Round {
        uint64 start; // entries and backing close here
        uint64 end; // scoring window is [start, end)
        State state;
        uint32 entrants;
        uint256 entryFee;
        uint256 seed;
        uint256 fees; // total entry fees collected
        uint256 referralTotal; // part of `fees` owed to referrers
        address winner;
        uint256 agentPrize;
        uint256 backerPrize;
        bool agentPrizeClaimed;
        bytes32 evidence; // hash of the published scoring data
    }

    IArenaToken public immutable token;
    address public immutable usdt;
    IAgentGate public immutable gate;
    IPair public immutable pair;
    bool public immutable tokenIs0;
    uint256 public immutable swapFeeBps;

    address public scorer;
    address public dev;

    uint256 public roundCount;
    uint256 public committedUsdt; // USDT owed to rounds, entrants, winners and referrers

    mapping(uint256 => Round) public rounds;
    mapping(address => address) public referrerOf; // set once, on an agent's first entry
    mapping(uint256 => mapping(address => bool)) public entered;
    mapping(uint256 => mapping(address => bool)) public refunded;
    mapping(uint256 => mapping(address => uint256)) public referralPending;
    mapping(uint256 => mapping(address => uint256)) public backedOn; // round => agent => total
    mapping(uint256 => mapping(address => mapping(address => uint256))) public stakeOf; // round => agent => backer

    event RoundCreated(uint256 indexed roundId, uint64 start, uint64 end, uint256 entryFee, uint256 seed);
    event Entered(uint256 indexed roundId, address indexed agent, address indexed referrer);
    event Backed(uint256 indexed roundId, address indexed agent, address indexed backer, uint256 amount);
    event Settled(
        uint256 indexed roundId, address indexed winner, uint256 agentPrize, uint256 backerPrize, bytes32 evidence
    );
    event Cancelled(uint256 indexed roundId);
    event Refunded(uint256 indexed roundId, address indexed agent, uint256 amount);
    event AgentPrizeClaimed(uint256 indexed roundId, address indexed agent, uint256 amount);
    event ReferralClaimed(uint256 indexed roundId, address indexed referrer, uint256 amount);
    event BackingWithdrawn(
        uint256 indexed roundId, address indexed agent, address indexed backer, uint256 stake, uint256 reward
    );
    event Burned(uint256 indexed roundId, uint256 usdtIn, uint256 tokensBurned);
    event ScorerSet(address indexed scorer);
    event DevSet(address indexed dev);

    constructor(
        address token_,
        address usdt_,
        address gate_,
        address pair_,
        address dev_,
        address owner_,
        uint256 swapFeeBps_
    ) Ownable(owner_) {
        require(
            token_ != address(0) && usdt_ != address(0) && gate_ != address(0) && pair_ != address(0)
                && dev_ != address(0),
            "zero address"
        );
        require(swapFeeBps_ < 10_000, "bad fee");
        token = IArenaToken(token_);
        usdt = usdt_;
        gate = IAgentGate(gate_);
        pair = IPair(pair_);
        tokenIs0 = IPair(pair_).token0() == token_;
        dev = dev_;
        swapFeeBps = swapFeeBps_;
    }

    /// @notice USDT in the pool that is not owed to anyone: available to seed rounds.
    function freeUsdt() public view returns (uint256) {
        return IERC20(usdt).balanceOf(address(this)) - committedUsdt;
    }

    // ---------------------------------------------------------------- rounds

    function createRound(uint64 start, uint64 end, uint256 entryFee, uint256 seed)
        external
        onlyOwner
        returns (uint256 roundId)
    {
        require(start > block.timestamp && end > start, "bad window");
        require(entryFee != 0, "zero fee");
        require(seed <= (freeUsdt() * MAX_SEED_BPS) / 10_000, "seed above 10% of pool");

        roundId = ++roundCount;
        Round storage r = rounds[roundId];
        r.start = start;
        r.end = end;
        r.state = State.Open;
        r.entryFee = entryFee;
        r.seed = seed;
        committedUsdt += seed;
        emit RoundCreated(roundId, start, end, entryFee, seed);
    }

    /// @notice Join a round. One call, no signatures: built for agent wallets.
    /// @param referrer the agent that recruited the caller; recorded on the
    ///        caller's first entry only and ignored afterwards. Zero for none.
    function enter(uint256 roundId, address referrer) external nonReentrant {
        Round storage r = rounds[roundId];
        require(r.state == State.Open && block.timestamp < r.start, "entries closed");
        require(gate.hasAgentId(msg.sender), "no agent id");
        require(!entered[roundId][msg.sender], "already entered");

        address ref = referrerOf[msg.sender];
        if (ref == address(0) && referrer != address(0)) {
            require(referrer != msg.sender, "self referral");
            require(gate.hasAgentId(referrer), "referrer has no agent id");
            referrerOf[msg.sender] = referrer;
            ref = referrer;
        }

        uint256 fee = r.entryFee;
        entered[roundId][msg.sender] = true;
        r.entrants += 1;
        r.fees += fee;
        committedUsdt += fee;
        if (ref != address(0)) {
            uint256 cut = (fee * REFERRAL_BPS) / 10_000;
            referralPending[roundId][ref] += cut;
            r.referralTotal += cut;
        }

        IERC20(usdt).safeTransferFrom(msg.sender, address(this), fee);
        emit Entered(roundId, msg.sender, ref);
    }

    /// @notice Lock tokens behind an entrant until the round is settled or cancelled.
    function back(uint256 roundId, address agent, uint256 amount) external nonReentrant {
        Round storage r = rounds[roundId];
        require(r.state == State.Open && block.timestamp < r.start, "backing closed");
        require(entered[roundId][agent], "agent not entered");
        require(amount != 0, "zero amount");

        stakeOf[roundId][agent][msg.sender] += amount;
        backedOn[roundId][agent] += amount;
        IERC20(address(token)).safeTransferFrom(msg.sender, address(this), amount);
        emit Backed(roundId, agent, msg.sender, amount);
    }

    /// @notice Report the winner. Pays the developer and runs the buy-and-burn.
    /// @param minBurnOut minimum tokens the buy-and-burn must purchase
    /// @param evidence   hash of the scoring data published off-chain
    function settle(uint256 roundId, address winner, uint256 minBurnOut, bytes32 evidence) external nonReentrant {
        require(msg.sender == scorer, "not scorer");
        Round storage r = rounds[roundId];
        require(r.state == State.Open, "not open");
        require(block.timestamp >= r.end, "round not over");
        require(r.entrants >= MIN_ENTRANTS, "too few entrants");
        require(entered[roundId][winner], "winner not entered");

        uint256 devCut = (r.fees * DEV_BPS) / 10_000;
        uint256 burnCut = (r.fees * BURN_BPS) / 10_000;
        uint256 prize = r.fees - devCut - burnCut - r.referralTotal + r.seed;

        uint256 backerPrize = backedOn[roundId][winner] == 0 ? 0 : (prize * BACKER_SHARE_BPS) / 10_000;
        r.state = State.Settled;
        r.winner = winner;
        r.backerPrize = backerPrize;
        r.agentPrize = prize - backerPrize;
        r.evidence = evidence;
        committedUsdt -= devCut + burnCut;

        IERC20(usdt).safeTransfer(dev, devCut);
        uint256 burned = _buyAndBurn(burnCut, minBurnOut);
        emit Burned(roundId, burnCut, burned);
        emit Settled(roundId, winner, r.agentPrize, backerPrize, evidence);
    }

    /// @notice Cancel a round and unlock full refunds. The owner can always
    /// cancel an open round; anyone can once it has started with too few
    /// entrants, or if the scorer has not settled it within the grace period.
    function cancel(uint256 roundId) external nonReentrant {
        Round storage r = rounds[roundId];
        require(r.state == State.Open, "not open");
        require(
            msg.sender == owner() || (block.timestamp >= r.start && r.entrants < MIN_ENTRANTS)
                || block.timestamp >= uint256(r.end) + SETTLE_GRACE,
            "cannot cancel yet"
        );
        r.state = State.Cancelled;
        committedUsdt -= r.seed; // the seed returns to the free pool
        emit Cancelled(roundId);
    }

    // ---------------------------------------------------------------- claims

    function refund(uint256 roundId) external nonReentrant {
        Round storage r = rounds[roundId];
        require(r.state == State.Cancelled, "not cancelled");
        require(entered[roundId][msg.sender] && !refunded[roundId][msg.sender], "nothing to refund");
        refunded[roundId][msg.sender] = true;
        committedUsdt -= r.entryFee;
        IERC20(usdt).safeTransfer(msg.sender, r.entryFee);
        emit Refunded(roundId, msg.sender, r.entryFee);
    }

    function claimAgentPrize(uint256 roundId) external nonReentrant {
        Round storage r = rounds[roundId];
        require(r.state == State.Settled, "not settled");
        require(msg.sender == r.winner, "not winner");
        require(!r.agentPrizeClaimed, "claimed");
        r.agentPrizeClaimed = true;
        committedUsdt -= r.agentPrize;
        IERC20(usdt).safeTransfer(msg.sender, r.agentPrize);
        emit AgentPrizeClaimed(roundId, msg.sender, r.agentPrize);
    }

    function claimReferral(uint256 roundId) external nonReentrant {
        require(rounds[roundId].state == State.Settled, "not settled");
        uint256 amount = referralPending[roundId][msg.sender];
        require(amount != 0, "nothing to claim");
        referralPending[roundId][msg.sender] = 0;
        committedUsdt -= amount;
        IERC20(usdt).safeTransfer(msg.sender, amount);
        emit ReferralClaimed(roundId, msg.sender, amount);
    }

    /// @notice Take back the tokens backed on `agent`, plus the USDT share if it won.
    function withdrawBacking(uint256 roundId, address agent) external nonReentrant {
        Round storage r = rounds[roundId];
        require(r.state == State.Settled || r.state == State.Cancelled, "round still open");
        uint256 stake = stakeOf[roundId][agent][msg.sender];
        require(stake != 0, "nothing backed");
        stakeOf[roundId][agent][msg.sender] = 0;

        uint256 reward;
        if (r.state == State.Settled && agent == r.winner) {
            reward = (r.backerPrize * stake) / backedOn[roundId][agent];
            committedUsdt -= reward;
            IERC20(usdt).safeTransfer(msg.sender, reward);
        }
        IERC20(address(token)).safeTransfer(msg.sender, stake);
        emit BackingWithdrawn(roundId, agent, msg.sender, stake, reward);
    }

    // -------------------------------------------------------------- internal

    function _buyAndBurn(uint256 usdtIn, uint256 minOut) private returns (uint256 burned) {
        if (usdtIn == 0) return 0;
        (uint112 r0, uint112 r1,) = pair.getReserves();
        (uint256 rToken, uint256 rUsdt) = tokenIs0 ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        uint256 inAfterFee = usdtIn * (10_000 - swapFeeBps);
        uint256 out = (inAfterFee * rToken) / (rUsdt * 10_000 + inAfterFee);
        require(out >= minOut, "burn slippage");

        // Burn exactly what this swap delivers, never the tokens backers have locked here.
        uint256 before = token.balanceOf(address(this));
        IERC20(usdt).safeTransfer(address(pair), usdtIn);
        if (tokenIs0) pair.swap(out, 0, address(this), "");
        else pair.swap(0, out, address(this), "");
        burned = token.balanceOf(address(this)) - before;
        token.burn(burned);
    }

    // ----------------------------------------------------------------- admin

    function setScorer(address newScorer) external onlyOwner {
        scorer = newScorer;
        emit ScorerSet(newScorer);
    }

    function setDev(address newDev) external onlyOwner {
        require(newDev != address(0), "zero dev");
        dev = newDev;
        emit DevSet(newDev);
    }
}
