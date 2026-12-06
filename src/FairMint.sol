// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IArenaToken, IPair, IAgentGate} from "./Interfaces.sol";

/// @title FairMint
/// @notice Agent-ID-gated share mint on a stepped price curve.
/// The developer's 10% is paid on every mint. The other 90% stays in this
/// contract until `finalize`, which in one transaction seeds liquidity, burns
/// the LP tokens, buys and burns, pays the Arena pool, burns everything unsold
/// and opens trading. There is no owner and no other way to withdraw it.
contract FairMint is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant TOTAL_SHARES = 10_000_000;
    uint256 public constant MAX_SHARES_PER_AGENT = 1_000;
    uint256 public constant TOKENS_PER_SHARE = 5_000e18; // 50% of supply to minters
    uint256 public constant LP_TOKENS_PER_SHARE = 3_500e18; // 35% of supply to liquidity

    uint256 public constant START_PRICE = 0.2e18; // USDT, 18 decimals on BNB Chain
    uint256 public constant PRICE_STEP = 0.001e18;
    uint256 public constant STEP_SIZE = 100_000; // shares per price step

    // Split of the raise, in basis points.
    uint256 public constant LP_BPS = 6_000;
    uint256 public constant ARENA_BPS = 2_000;
    uint256 public constant DEV_BPS = 1_000;
    // The remaining 10% buys the token and burns it.

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    IArenaToken public immutable token;
    address public immutable usdt;
    IAgentGate public immutable gate;
    IPair public immutable pair;
    address public immutable dev; // developer multisig
    address public immutable arenaPool;
    uint256 public immutable startTime;
    uint256 public immutable deadline;
    uint256 public immutable swapFeeBps; // pair's swap fee, 25 on PancakeSwap V2

    uint256 public sold; // shares
    uint256 public raised; // USDT
    uint256 public devPaid; // USDT already sent to the developer multisig
    bool public finalized;
    mapping(address => uint256) public sharesOf;

    event Minted(address indexed agent, uint256 shares, uint256 cost);
    event Finalized(uint256 raised, uint256 lpUsdt, uint256 devUsdt, uint256 arenaUsdt, uint256 tokensBurned);

    constructor(
        address token_,
        address usdt_,
        address gate_,
        address pair_,
        address dev_,
        address arenaPool_,
        uint256 startTime_,
        uint256 deadline_,
        uint256 swapFeeBps_
    ) {
        require(
            token_ != address(0) && usdt_ != address(0) && gate_ != address(0) && pair_ != address(0)
                && dev_ != address(0) && arenaPool_ != address(0),
            "zero address"
        );
        require(deadline_ > startTime_, "bad window");
        require(swapFeeBps_ < 10_000, "bad fee");
        token = IArenaToken(token_);
        usdt = usdt_;
        gate = IAgentGate(gate_);
        pair = IPair(pair_);
        dev = dev_;
        arenaPool = arenaPool_;
        startTime = startTime_;
        deadline = deadline_;
        swapFeeBps = swapFeeBps_;
    }

    /// @notice Price of the next share, in USDT.
    function currentPrice() external view returns (uint256) {
        return START_PRICE + (sold / STEP_SIZE) * PRICE_STEP;
    }

    /// @notice USDT cost of `shares` when `fromSold` shares are already sold.
    function cost(uint256 fromSold, uint256 shares) public pure returns (uint256 total) {
        uint256 at = fromSold;
        uint256 left = shares;
        while (left != 0) {
            uint256 step = at / STEP_SIZE;
            uint256 room = (step + 1) * STEP_SIZE - at;
            uint256 n = left < room ? left : room;
            total += n * (START_PRICE + step * PRICE_STEP);
            at += n;
            left -= n;
        }
    }

    /// @notice Mint shares. One call, no signatures: built for agent wallets.
    /// @param shares    number of shares to mint
    /// @param maxCost   revert if the USDT cost exceeds this
    function mint(uint256 shares, uint256 maxCost) external nonReentrant {
        require(block.timestamp >= startTime, "not started");
        require(!finalized && block.timestamp < deadline, "closed");
        require(shares != 0, "zero shares");
        require(gate.hasAgentId(msg.sender), "no agent id");
        require(sharesOf[msg.sender] + shares <= MAX_SHARES_PER_AGENT, "agent cap");
        require(sold + shares <= TOTAL_SHARES, "sold out");

        uint256 price = cost(sold, shares);
        require(price <= maxCost, "cost above max");

        sharesOf[msg.sender] += shares;
        sold += shares;
        raised += price;

        // The developer's 10% is paid straight away; the rest waits for finalize.
        uint256 devCut = (price * DEV_BPS) / 10_000;
        devPaid += devCut;

        IERC20(usdt).safeTransferFrom(msg.sender, address(this), price);
        IERC20(usdt).safeTransfer(dev, devCut);
        IERC20(address(token)).safeTransfer(msg.sender, shares * TOKENS_PER_SHARE);
        emit Minted(msg.sender, shares, price);
    }

    /// @notice Launch. Callable by anyone once the mint sells out or the deadline passes.
    function finalize() external nonReentrant {
        require(!finalized, "finalized");
        require(sold == TOTAL_SHARES || block.timestamp >= deadline, "mint still open");
        require(sold != 0, "nothing sold");
        require(token.isPair(address(pair)), "pair not flagged");
        finalized = true;

        uint256 lpUsdt = (raised * LP_BPS) / 10_000;
        uint256 arenaUsdt = (raised * ARENA_BPS) / 10_000;
        uint256 devUsdt = devPaid; // already sent, mint by mint
        uint256 burnUsdt = raised - lpUsdt - arenaUsdt - devUsdt;

        // Seed liquidity by paying the pair directly, so a third party cannot
        // block the launch by donating to the pair first. LP goes to the dead address.
        IERC20(address(token)).safeTransfer(address(pair), sold * LP_TOKENS_PER_SHARE);
        IERC20(usdt).safeTransfer(address(pair), lpUsdt);
        pair.mint(DEAD);

        // Buy with 10% of the raise, then burn what was bought plus everything unsold.
        _buy(burnUsdt);
        uint256 toBurn = token.balanceOf(address(this));
        token.burn(toBurn);

        IERC20(usdt).safeTransfer(arenaPool, arenaUsdt);

        token.enableTrading();
        emit Finalized(raised, lpUsdt, devUsdt, arenaUsdt, toBurn);
    }

    function _buy(uint256 usdtIn) private {
        if (usdtIn == 0) return;
        (uint112 r0, uint112 r1,) = pair.getReserves();
        bool tokenIs0 = pair.token0() == address(token);
        (uint256 rToken, uint256 rUsdt) = tokenIs0 ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));

        uint256 inAfterFee = usdtIn * (10_000 - swapFeeBps);
        uint256 out = (inAfterFee * rToken) / (rUsdt * 10_000 + inAfterFee);

        IERC20(usdt).safeTransfer(address(pair), usdtIn);
        if (tokenIs0) pair.swap(out, 0, address(this), "");
        else pair.swap(0, out, address(this), "");
    }
}
