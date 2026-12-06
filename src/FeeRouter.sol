// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {IPair} from "./Interfaces.sol";

/// @title FeeRouter
/// @notice Receives the token's trading tax, sells it to USDT in small batches
/// and splits the proceeds 50/50 between the developer multisig and stakers.
/// Selling happens here, not inside token transfers, so trades stay cheap and
/// the tax can never make a user's swap revert.
contract FeeRouter is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant COOLDOWN = 10 minutes;
    uint256 public constant MAX_BATCH_BPS = 50; // each sale is at most 0.5% of the pool's tokens

    address public immutable token;
    address public immutable usdt;
    IPair public immutable pair;
    bool public immutable tokenIs0;
    uint256 public immutable swapFeeBps; // pair's swap fee, 25 on PancakeSwap V2

    address public keeper;
    address public dev; // developer multisig
    address public staking; // set once; receives the holders' half

    uint256 public lastRun;
    uint256 public heldForStakers; // holders' USDT accrued before staking is set

    event Processed(uint256 tokensSold, uint256 usdtOut, uint256 toDev, uint256 toStakers);
    event KeeperSet(address indexed keeper);
    event DevSet(address indexed dev);
    event StakingSet(address indexed staking, uint256 flushed);

    constructor(address token_, address usdt_, address pair_, address dev_, address owner_, uint256 swapFeeBps_)
        Ownable(owner_)
    {
        require(
            token_ != address(0) && usdt_ != address(0) && pair_ != address(0) && dev_ != address(0), "zero address"
        );
        require(swapFeeBps_ < 10_000, "bad fee");
        token = token_;
        usdt = usdt_;
        pair = IPair(pair_);
        tokenIs0 = IPair(pair_).token0() == token_;
        dev = dev_;
        swapFeeBps = swapFeeBps_;
    }

    /// @notice Sell one batch of tax tokens and distribute the USDT.
    /// @param maxIn   upper bound on tokens to sell this run
    /// @param minOut  minimum USDT to accept, computed off-chain by the keeper
    function process(uint256 maxIn, uint256 minOut) external nonReentrant {
        require(msg.sender == keeper, "not keeper");
        require(block.timestamp >= lastRun + COOLDOWN, "cooldown");

        (uint112 r0, uint112 r1,) = pair.getReserves();
        (uint256 rToken, uint256 rUsdt) = tokenIs0 ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));

        uint256 amountIn = IERC20(token).balanceOf(address(this));
        uint256 cap = (rToken * MAX_BATCH_BPS) / 10_000;
        if (amountIn > cap) amountIn = cap;
        if (amountIn > maxIn) amountIn = maxIn;
        require(amountIn != 0, "nothing to sell");

        uint256 inAfterFee = amountIn * (10_000 - swapFeeBps);
        uint256 out = (inAfterFee * rUsdt) / (rToken * 10_000 + inAfterFee);
        require(out >= minOut && out != 0, "slippage");

        lastRun = block.timestamp;

        IERC20(token).safeTransfer(address(pair), amountIn);
        if (tokenIs0) pair.swap(0, out, address(this), "");
        else pair.swap(out, 0, address(this), "");

        uint256 toDev = out / 2;
        uint256 toStakers = out - toDev;
        IERC20(usdt).safeTransfer(dev, toDev);
        if (staking != address(0)) IERC20(usdt).safeTransfer(staking, toStakers);
        else heldForStakers += toStakers;

        emit Processed(amountIn, out, toDev, toStakers);
    }

    // ----------------------------------------------------------------- admin

    function setKeeper(address newKeeper) external onlyOwner {
        keeper = newKeeper;
        emit KeeperSet(newKeeper);
    }

    function setDev(address newDev) external onlyOwner {
        require(newDev != address(0), "zero dev");
        dev = newDev;
        emit DevSet(newDev);
    }

    /// @notice Set once, so the holders' share can never be redirected afterwards.
    function setStaking(address newStaking) external onlyOwner nonReentrant {
        require(staking == address(0), "staking set");
        require(newStaking != address(0), "zero staking");
        staking = newStaking;
        uint256 held = heldForStakers;
        heldForStakers = 0;
        if (held != 0) IERC20(usdt).safeTransfer(newStaking, held);
        emit StakingSet(newStaking, held);
    }
}
