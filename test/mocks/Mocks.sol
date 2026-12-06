// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

contract MockUSDT {
    string public constant name = "Mock USDT";
    string public constant symbol = "USDT";
    uint8 public constant decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockGate {
    mapping(address => bool) public hasAgentId;

    function set(address account, bool has) external {
        hasAgentId[account] = has;
    }
}

/// @dev Minimal constant-product pair with the V2 interface and a 0.25% fee.
contract MockPair {
    uint256 private constant FEE_BPS = 25;
    address public token0;
    address public token1;
    uint112 private reserve0;
    uint112 private reserve1;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;

    constructor(address a, address b) {
        (token0, token1) = a < b ? (a, b) : (b, a);
    }

    function getReserves() external view returns (uint112, uint112, uint32) {
        return (reserve0, reserve1, uint32(block.timestamp));
    }

    function mint(address to) external returns (uint256 liquidity) {
        uint256 b0 = IERC20Like(token0).balanceOf(address(this));
        uint256 b1 = IERC20Like(token1).balanceOf(address(this));
        uint256 a0 = b0 - reserve0;
        uint256 a1 = b1 - reserve1;
        if (totalSupply == 0) {
            liquidity = _sqrt(a0 * a1) - 1000;
            totalSupply = 1000;
        } else {
            uint256 l0 = (a0 * totalSupply) / reserve0;
            uint256 l1 = (a1 * totalSupply) / reserve1;
            liquidity = l0 < l1 ? l0 : l1;
        }
        require(liquidity > 0, "no liquidity");
        totalSupply += liquidity;
        balanceOf[to] += liquidity;
        _update(b0, b1);
    }

    function swap(uint256 out0, uint256 out1, address to, bytes calldata) external {
        require(out0 < reserve0 && out1 < reserve1, "insufficient liquidity");
        if (out0 > 0) IERC20Like(token0).transfer(to, out0);
        if (out1 > 0) IERC20Like(token1).transfer(to, out1);
        uint256 b0 = IERC20Like(token0).balanceOf(address(this));
        uint256 b1 = IERC20Like(token1).balanceOf(address(this));
        uint256 in0 = b0 > reserve0 - out0 ? b0 - (reserve0 - out0) : 0;
        uint256 in1 = b1 > reserve1 - out1 ? b1 - (reserve1 - out1) : 0;
        require(in0 > 0 || in1 > 0, "no input");
        uint256 adj0 = b0 * 10_000 - in0 * FEE_BPS;
        uint256 adj1 = b1 * 10_000 - in1 * FEE_BPS;
        require(adj0 * adj1 >= uint256(reserve0) * uint256(reserve1) * 1e8, "K");
        _update(b0, b1);
    }

    function sync() external {
        _update(IERC20Like(token0).balanceOf(address(this)), IERC20Like(token1).balanceOf(address(this)));
    }

    function _update(uint256 b0, uint256 b1) private {
        reserve0 = uint112(b0);
        reserve1 = uint112(b1);
    }

    function _sqrt(uint256 y) private pure returns (uint256 z) {
        if (y > 3) {
            z = y;
            uint256 x = y / 2 + 1;
            while (x < z) {
                z = x;
                x = (y / x + x) / 2;
            }
        } else if (y != 0) {
            z = 1;
        }
    }
}
