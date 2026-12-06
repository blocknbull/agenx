// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Burnable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";

/// @title ArenaToken
/// @notice Fixed-supply BEP-20 with a trading tax capped at 3%.
/// Balances, allowances, burning and two-step ownership are OpenZeppelin's
/// unmodified contracts. The only code added here is the tax, the pre-launch
/// lock (lifted once and for good) and their settings. There is no mint
/// function, no blacklist and no pause.
contract ArenaToken is ERC20, ERC20Burnable, Ownable2Step {
    uint256 public constant INITIAL_SUPPLY = 100_000_000_000e18; // 100 billion
    uint256 public constant MAX_TAX_BPS = 300; // 3%, hard cap
    uint256 private constant BPS = 10_000;

    uint256 public taxBps = MAX_TAX_BPS;
    address public feeRouter; // receives tax tokens
    address public launcher; // the only address allowed to enable trading
    bool public tradingEnabled;

    mapping(address => bool) public isPair; // AMM pairs: transfers to/from are taxed
    mapping(address => bool) public isExempt; // our own contracts only

    event TaxChanged(uint256 taxBps);
    event PairSet(address indexed pair, bool flagged);
    event ExemptSet(address indexed account, bool exempt);
    event FeeRouterSet(address indexed feeRouter);
    event LauncherSet(address indexed launcher);
    event TradingEnabled();

    constructor(address initialOwner) ERC20("AgenX", "AGENX") Ownable(initialOwner) {
        isExempt[initialOwner] = true;
        emit ExemptSet(initialOwner, true);
        _mint(initialOwner, INITIAL_SUPPLY); // the only mint; nothing else can create tokens
    }

    /// @dev Every balance change goes through here. Mints and burns pass
    /// straight to OpenZeppelin; transfers get the launch lock and the tax.
    function _update(address from, address to, uint256 amount) internal override {
        if (from == address(0) || to == address(0)) {
            super._update(from, to, amount);
            return;
        }

        bool exempt = isExempt[from] || isExempt[to];
        if (!tradingEnabled) require(exempt, "not launched");

        uint256 fee;
        if (!exempt && (isPair[from] || isPair[to])) {
            fee = (amount * taxBps) / BPS;
        }
        if (fee != 0) super._update(from, feeRouter, fee);
        super._update(from, to, amount - fee);
    }

    // ----------------------------------------------------------------- admin

    /// @notice Tax can be lowered or restored, never set above 3%.
    function setTaxBps(uint256 newTaxBps) external onlyOwner {
        require(newTaxBps <= MAX_TAX_BPS, "above cap");
        taxBps = newTaxBps;
        emit TaxChanged(newTaxBps);
    }

    function setPair(address pair, bool flagged) external onlyOwner {
        isPair[pair] = flagged;
        emit PairSet(pair, flagged);
    }

    function setExempt(address account, bool exempt) external onlyOwner {
        isExempt[account] = exempt;
        emit ExemptSet(account, exempt);
    }

    function setFeeRouter(address newFeeRouter) external onlyOwner {
        require(newFeeRouter != address(0), "zero router");
        feeRouter = newFeeRouter;
        isExempt[newFeeRouter] = true;
        emit FeeRouterSet(newFeeRouter);
        emit ExemptSet(newFeeRouter, true);
    }

    /// @notice Set once. The launcher (FairMint) is the only way to open trading.
    function setLauncher(address newLauncher) external onlyOwner {
        require(launcher == address(0), "launcher set");
        require(newLauncher != address(0), "zero launcher");
        launcher = newLauncher;
        emit LauncherSet(newLauncher);
    }

    /// @notice One-way switch; there is no function to turn trading off again.
    function enableTrading() external {
        require(msg.sender == launcher, "not launcher");
        require(feeRouter != address(0), "no fee router");
        require(!tradingEnabled, "already enabled");
        tradingEnabled = true;
        emit TradingEnabled();
    }
}
