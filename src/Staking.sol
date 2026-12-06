// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Staking
/// @notice Stake the token, earn the holders' half of the trading tax in USDT.
/// The FeeRouter simply transfers USDT here. Anything that arrives is released
/// to stakers evenly over the following 7 days, so staking just before a
/// payout and leaving just after earns almost nothing. There is no owner, no
/// lock-up and no fee: stakers can always withdraw their tokens.
contract Staking is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant DURATION = 7 days;
    uint256 public constant MIN_NEW_REWARD = 1e18; // 1 USDT; smaller arrivals wait
    uint256 private constant PRECISION = 1e18;

    address public immutable token;
    address public immutable usdt;

    uint256 public totalStaked;
    mapping(address => uint256) public stakedOf;

    uint256 public rewardRate; // USDT per second, scaled by PRECISION
    uint256 public periodFinish;
    uint256 public lastUpdate;
    uint256 public rewardPerTokenStored; // scaled by PRECISION
    uint256 public accountedUsdt; // USDT balance already scheduled or owed

    mapping(address => uint256) public rewardPerTokenPaid;
    mapping(address => uint256) public unclaimed;

    event Staked(address indexed account, uint256 amount);
    event Unstaked(address indexed account, uint256 amount);
    event Claimed(address indexed account, uint256 amount);
    event RewardAdded(uint256 amount, uint256 periodFinish);

    constructor(address token_, address usdt_) {
        require(token_ != address(0) && usdt_ != address(0), "zero address");
        require(token_ != usdt_, "same token");
        token = token_;
        usdt = usdt_;
    }

    // ------------------------------------------------------------------ user

    function stake(uint256 amount) external nonReentrant {
        require(amount != 0, "zero amount");
        _update(msg.sender);
        totalStaked += amount;
        stakedOf[msg.sender] += amount;
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        emit Staked(msg.sender, amount);
    }

    function unstake(uint256 amount) external nonReentrant {
        _unstake(amount);
    }

    function claim() external nonReentrant returns (uint256) {
        return _claim();
    }

    function exit() external nonReentrant {
        _unstake(stakedOf[msg.sender]);
        _claim();
    }

    function _unstake(uint256 amount) private {
        require(amount != 0, "zero amount");
        require(stakedOf[msg.sender] >= amount, "balance");
        _update(msg.sender);
        totalStaked -= amount;
        stakedOf[msg.sender] -= amount;
        IERC20(token).safeTransfer(msg.sender, amount);
        emit Unstaked(msg.sender, amount);
    }

    function _claim() private returns (uint256 amount) {
        _update(msg.sender);
        amount = unclaimed[msg.sender];
        if (amount != 0) {
            unclaimed[msg.sender] = 0;
            accountedUsdt -= amount;
            IERC20(usdt).safeTransfer(msg.sender, amount);
            emit Claimed(msg.sender, amount);
        }
    }

    /// @notice Schedule any USDT that has arrived since the last interaction.
    function sync() external nonReentrant {
        _update(address(0));
    }

    // ----------------------------------------------------------------- views

    /// @notice USDT claimable by `account` now (excludes USDT not yet synced).
    function earned(address account) public view returns (uint256) {
        return (stakedOf[account] * (_rewardPerToken() - rewardPerTokenPaid[account])) / PRECISION + unclaimed[account];
    }

    function _rewardPerToken() private view returns (uint256) {
        if (totalStaked == 0) return rewardPerTokenStored;
        uint256 until = block.timestamp < periodFinish ? block.timestamp : periodFinish;
        if (until <= lastUpdate) return rewardPerTokenStored;
        return rewardPerTokenStored + ((until - lastUpdate) * rewardRate) / totalStaked;
    }

    // -------------------------------------------------------------- internal

    function _update(address account) private {
        // 1. Accrue the running stream up to now.
        if (totalStaked == 0) {
            // Nobody to pay: pause the stream instead of losing it.
            if (periodFinish > lastUpdate) periodFinish = block.timestamp + (periodFinish - lastUpdate);
            lastUpdate = block.timestamp;
        } else {
            rewardPerTokenStored = _rewardPerToken();
            uint256 until = block.timestamp < periodFinish ? block.timestamp : periodFinish;
            if (until > lastUpdate) lastUpdate = until;
        }

        // 2. Fold newly arrived USDT into a fresh 7-day stream.
        uint256 fresh = IERC20(usdt).balanceOf(address(this)) - accountedUsdt;
        if (fresh >= MIN_NEW_REWARD) {
            uint256 leftover = periodFinish > block.timestamp ? (periodFinish - block.timestamp) * rewardRate : 0;
            rewardRate = (leftover + fresh * PRECISION) / DURATION;
            periodFinish = block.timestamp + DURATION;
            lastUpdate = block.timestamp;
            accountedUsdt += fresh;
            emit RewardAdded(fresh, periodFinish);
        }

        // 3. Settle the account.
        if (account != address(0)) {
            unclaimed[account] = earned(account);
            rewardPerTokenPaid[account] = rewardPerTokenStored;
        }
    }
}
