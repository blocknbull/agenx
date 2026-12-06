// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TeamVesting
/// @notice Holds the team's tokens and releases them in a straight line from
/// `start` to `start + duration`. Nobody, including the team, can speed it up,
/// pause it or take the tokens back out any other way.
contract TeamVesting is ReentrancyGuard {
    using SafeERC20 for IERC20;

    address public immutable token;
    uint256 public immutable start;
    uint256 public immutable duration;

    address public beneficiary;
    uint256 public released;

    event Released(address indexed to, uint256 amount);
    event BeneficiaryChanged(address indexed from, address indexed to);

    constructor(address token_, address beneficiary_, uint256 start_, uint256 duration_) {
        require(token_ != address(0) && beneficiary_ != address(0), "zero address");
        require(duration_ != 0, "zero duration");
        token = token_;
        beneficiary = beneficiary_;
        start = start_;
        duration = duration_;
        emit BeneficiaryChanged(address(0), beneficiary_);
    }

    /// @notice Total vested so far, counting what has already been released.
    function vested() public view returns (uint256) {
        uint256 total = IERC20(token).balanceOf(address(this)) + released;
        if (block.timestamp <= start) return 0;
        uint256 elapsed = block.timestamp - start;
        if (elapsed >= duration) return total;
        return (total * elapsed) / duration;
    }

    function releasable() public view returns (uint256) {
        return vested() - released;
    }

    /// @notice Send everything vested so far to the beneficiary. Anyone may call.
    function release() external nonReentrant returns (uint256 amount) {
        amount = releasable();
        require(amount != 0, "nothing vested");
        released += amount;
        IERC20(token).safeTransfer(beneficiary, amount);
        emit Released(beneficiary, amount);
    }

    /// @notice Only the current beneficiary can redirect future releases.
    function setBeneficiary(address newBeneficiary) external {
        require(msg.sender == beneficiary, "not beneficiary");
        require(newBeneficiary != address(0), "zero beneficiary");
        emit BeneficiaryChanged(beneficiary, newBeneficiary);
        beneficiary = newBeneficiary;
    }
}
