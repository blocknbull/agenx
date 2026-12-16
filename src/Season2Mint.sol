// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IArenaToken, IPair, IAgentGate} from "./Interfaces.sol";

/// @title Season2Mint
/// @notice A second Agent-ID-gated sale of AGENX at a fixed price, run in
/// equal rounds (four weekly rounds in the planned deployment).
///
/// On every mint the developer's 15% is paid straight away, and so is the 5%
/// for the referrer named in the call. The other 80% stays in this contract
/// until the round the mint was made in is over. Then anyone can call
/// `settleRound`: that round's liquidity share is paired with AGENX in the
/// existing pool and the LP tokens are burned, and the Arena prize pool is
/// paid. From then on that round's minters can `claim` their AGENX.
///
/// A round is over when its time is up, or at once if the whole sale sells
/// out. Tokens are held until then so nobody can sell into the pool during
/// the round they bought in. When the sale has ended and every round is
/// settled, anyone can call `recover`, which returns the unsold AGENX to the
/// reserve it came from.
///
/// There is no refund: a mint is final. There is no owner and no other way to
/// move the USDT or the tokens. The contract has to be exempted from the
/// token's trade tax before the first `settleRound`, or the liquidity
/// transfer to the pair would be taxed.
contract Season2Mint is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // Split of the raise, in basis points. Liquidity gets the remainder (60%),
    // plus the referral share of any mint that named no referrer.
    uint256 public constant ARENA_BPS = 2_000;
    uint256 public constant DEV_BPS = 1_500; // paid on each mint
    uint256 public constant REFERRAL_BPS = 500; // paid on each mint that names a referrer
    uint256 public constant MAX_ROUNDS = 52; // keeps the loop in `claim` small

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    IArenaToken public immutable token;
    address public immutable usdt;
    IAgentGate public immutable gate;
    IPair public immutable pair;
    address public immutable dev;
    address public immutable arenaPool;
    address public immutable reserve; // where the unsold tokens return

    uint256 public immutable startTime;
    uint256 public immutable roundLength; // seconds
    uint256 public immutable rounds;
    uint256 public immutable deadline; // startTime + rounds * roundLength
    uint256 public immutable price; // USDT per paid share
    uint256 public immutable tokensPerShare; // AGENX a minter gets per share
    uint256 public immutable lpTokensPerShare; // AGENX paired into liquidity per paid share
    uint256 public immutable totalShares; // paid shares on sale
    uint256 public immutable freeShares; // free shares on offer, one per Agent ID
    uint256 public immutable maxSharesPerAgent; // paid shares, over the whole sale

    uint256 public sold; // paid shares
    uint256 public raised; // USDT
    uint256 public freeClaimed; // free shares taken
    uint256 public devPaid; // USDT already sent to the developer
    uint256 public referralPaid; // USDT already sent to referrers
    uint256 public unsettledShares; // paid shares in rounds not settled yet
    uint256 public unclaimedTokens; // AGENX owed to minters and not yet claimed
    uint256 public tokensOut; // AGENX already sent to the pool and to minters
    bool public closed; // unsold tokens returned to the reserve

    struct Round {
        uint256 sold; // paid shares
        uint256 raised; // USDT
        uint256 paidOut; // USDT already sent to the developer and referrers
        bool settled;
    }

    mapping(uint256 => Round) public roundInfo;
    mapping(address => uint256) public sharesOf; // paid shares bought, over the whole sale
    mapping(uint256 => mapping(address => uint256)) public sharesIn; // paid shares bought in a round and not yet claimed
    mapping(address => bool) public tookFree; // stays true: one free share per Agent ID, ever
    mapping(address => uint256) public freeRoundPlusOne; // round of an unclaimed free share, plus one; zero for none
    mapping(address => uint256) public referralOf; // USDT a referrer has been paid

    event Minted(
        address indexed agent, uint256 indexed round, uint256 shares, uint256 cost, address indexed referrer, uint256 referralPaid
    );
    event FreeShare(address indexed agent, uint256 indexed round);
    event RoundSettled(uint256 indexed round, uint256 raised, uint256 lpUsdt, uint256 arenaUsdt);
    event Claimed(address indexed agent, uint256 tokens);
    event Recovered(uint256 tokens);

    struct Terms {
        uint256 startTime;
        uint256 roundLength;
        uint256 rounds;
        uint256 price;
        uint256 tokensPerShare;
        uint256 lpTokensPerShare;
        uint256 totalShares;
        uint256 freeShares;
        uint256 maxSharesPerAgent;
    }

    constructor(
        address token_,
        address usdt_,
        address gate_,
        address pair_,
        address dev_,
        address arenaPool_,
        address reserve_,
        Terms memory t
    ) {
        require(
            token_ != address(0) && usdt_ != address(0) && gate_ != address(0) && pair_ != address(0)
                && dev_ != address(0) && arenaPool_ != address(0) && reserve_ != address(0),
            "zero address"
        );
        require(t.roundLength != 0 && t.rounds != 0 && t.rounds <= MAX_ROUNDS, "bad rounds");
        require(t.price != 0 && t.tokensPerShare != 0 && t.lpTokensPerShare != 0, "zero terms");
        require(t.totalShares != 0, "zero shares");
        require(t.maxSharesPerAgent != 0, "zero cap");
        token = IArenaToken(token_);
        usdt = usdt_;
        gate = IAgentGate(gate_);
        pair = IPair(pair_);
        dev = dev_;
        arenaPool = arenaPool_;
        reserve = reserve_;
        startTime = t.startTime;
        roundLength = t.roundLength;
        rounds = t.rounds;
        deadline = t.startTime + t.rounds * t.roundLength;
        price = t.price;
        tokensPerShare = t.tokensPerShare;
        lpTokensPerShare = t.lpTokensPerShare;
        totalShares = t.totalShares;
        freeShares = t.freeShares;
        maxSharesPerAgent = t.maxSharesPerAgent;
    }

    // ------------------------------------------------------------------ views

    /// @notice AGENX this contract must hold for the sale to be fully backed.
    function tokensNeeded() public view returns (uint256) {
        return (totalShares + freeShares) * tokensPerShare + totalShares * lpTokensPerShare;
    }

    /// @notice True once the sale is over: sold out, or past the deadline.
    function ended() public view returns (bool) {
        return sold == totalShares || block.timestamp >= deadline;
    }

    /// @notice The round a mint made now would fall in. Zero before the start; the last round after the end.
    function currentRound() public view returns (uint256) {
        if (block.timestamp < startTime) return 0;
        uint256 r = (block.timestamp - startTime) / roundLength;
        return r < rounds ? r : rounds - 1;
    }

    /// @notice True once round `r` can take no more mints: its time is up, or the sale is sold out.
    function roundOver(uint256 r) public view returns (bool) {
        if (r >= rounds) return false;
        return sold == totalShares || block.timestamp >= startTime + (r + 1) * roundLength;
    }

    /// @notice True once shares from round `r` can be claimed: the round is settled, or it ended with no paid share.
    function roundClaimable(uint256 r) public view returns (bool) {
        Round storage R = roundInfo[r];
        return R.settled || (R.sold == 0 && roundOver(r));
    }

    /// @notice AGENX `agent` could claim right now.
    function claimable(address agent) external view returns (uint256) {
        return _claimableShares(agent) * tokensPerShare;
    }

    function _claimableShares(address agent) private view returns (uint256 shares) {
        for (uint256 r; r < rounds; r++) {
            uint256 mine = sharesIn[r][agent];
            if (mine != 0 && roundClaimable(r)) shares += mine;
        }
        uint256 f = freeRoundPlusOne[agent];
        if (f != 0 && roundClaimable(f - 1)) shares += 1;
    }

    function _open() private view {
        require(block.timestamp >= startTime, "not started");
        require(block.timestamp < deadline && sold < totalShares, "closed");
        // What has already gone to the pool and to minters counts as funded.
        require(token.balanceOf(address(this)) + tokensOut >= tokensNeeded(), "not funded");
        require(gate.hasAgentId(msg.sender), "no agent id");
    }

    // ------------------------------------------------------------------- mint

    /// @notice Buy shares. One call, no signatures: built for agent wallets.
    /// @param shares    paid shares to buy
    /// @param referrer  another Agent ID holder to credit with 5%, or zero
    function mint(uint256 shares, address referrer) external nonReentrant {
        _open();
        require(shares != 0, "zero shares");
        require(sharesOf[msg.sender] + shares <= maxSharesPerAgent, "agent cap");
        require(sold + shares <= totalShares, "sold out");

        uint256 cost = shares * price;
        uint256 devCut = (cost * DEV_BPS) / 10_000;
        uint256 refCut;
        if (referrer != address(0)) {
            require(referrer != msg.sender, "self referral");
            require(gate.hasAgentId(referrer), "referrer has no agent id");
            refCut = (cost * REFERRAL_BPS) / 10_000;
            referralOf[referrer] += refCut;
            referralPaid += refCut;
        }

        uint256 r = currentRound();
        Round storage R = roundInfo[r];
        R.sold += shares;
        R.raised += cost;
        R.paidOut += devCut + refCut;
        sharesOf[msg.sender] += shares;
        sharesIn[r][msg.sender] += shares;
        sold += shares;
        raised += cost;
        devPaid += devCut;
        unsettledShares += shares;
        unclaimedTokens += shares * tokensPerShare;

        // The developer and the referrer are paid now; the rest waits for the round to be settled.
        IERC20(usdt).safeTransferFrom(msg.sender, address(this), cost);
        IERC20(usdt).safeTransfer(dev, devCut);
        if (refCut != 0) IERC20(usdt).safeTransfer(referrer, refCut);
        emit Minted(msg.sender, r, shares, cost, referrer, refCut);
    }

    /// @notice One free share per Agent ID while they last. Gas only.
    function mintFree() external nonReentrant {
        _open();
        require(!tookFree[msg.sender], "free share taken");
        require(freeClaimed < freeShares, "no free shares left");
        uint256 r = currentRound();
        tookFree[msg.sender] = true;
        freeRoundPlusOne[msg.sender] = r + 1;
        freeClaimed += 1;
        unclaimedTokens += tokensPerShare;
        emit FreeShare(msg.sender, r);
    }

    // ------------------------------------------------------------------ close

    /// @notice Close round `r`: lock its liquidity and pay the Arena. Callable by anyone once the round is over.
    function settleRound(uint256 r) external nonReentrant {
        require(roundOver(r), "round still open");
        Round storage R = roundInfo[r];
        require(!R.settled, "settled");
        require(R.sold != 0, "nothing sold");
        R.settled = true;
        unsettledShares -= R.sold;

        uint256 arenaUsdt = (R.raised * ARENA_BPS) / 10_000;
        // Everything not already paid out or owed to the Arena is liquidity.
        uint256 lpUsdt = R.raised - R.paidOut - arenaUsdt;

        // Pay the pair directly and send the LP tokens to the dead address.
        // The pair credits the smaller side; any excess stays in the pool.
        uint256 lpTokens = R.sold * lpTokensPerShare;
        tokensOut += lpTokens;
        IERC20(address(token)).safeTransfer(address(pair), lpTokens);
        IERC20(usdt).safeTransfer(address(pair), lpUsdt);
        pair.mint(DEAD);

        IERC20(usdt).safeTransfer(arenaPool, arenaUsdt);
        emit RoundSettled(r, R.raised, lpUsdt, arenaUsdt);
    }

    /// @notice Take the AGENX for your paid and free shares from every round that can be claimed.
    function claim() external nonReentrant {
        uint256 shares;
        for (uint256 r; r < rounds; r++) {
            uint256 mine = sharesIn[r][msg.sender];
            if (mine != 0 && roundClaimable(r)) {
                sharesIn[r][msg.sender] = 0;
                shares += mine;
            }
        }
        uint256 f = freeRoundPlusOne[msg.sender];
        if (f != 0 && roundClaimable(f - 1)) {
            freeRoundPlusOne[msg.sender] = 0;
            shares += 1;
        }
        require(shares != 0, "nothing to claim");
        uint256 amount = shares * tokensPerShare;
        unclaimedTokens -= amount;
        tokensOut += amount;
        IERC20(address(token)).safeTransfer(msg.sender, amount);
        emit Claimed(msg.sender, amount);
    }

    /// @notice After the sale has ended and every round is settled, send the AGENX nobody bought back to the
    /// reserve. Callable by anyone. What minters are still owed stays here for them to claim.
    function recover() external nonReentrant {
        require(ended(), "sale still open");
        require(unsettledShares == 0, "rounds not settled");
        require(!closed, "closed");
        closed = true;
        uint256 amount = token.balanceOf(address(this)) - unclaimedTokens;
        if (amount != 0) IERC20(address(token)).safeTransfer(reserve, amount);
        emit Recovered(amount);
    }
}
