// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ArenaToken} from "../src/ArenaToken.sol";
import {FairMint} from "../src/FairMint.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {Staking} from "../src/Staking.sol";
import {AgentIdGate} from "../src/AgentIdGate.sol";
import {Arena} from "../src/Arena.sol";
import {Timelock} from "../src/Timelock.sol";
import {AgentDrop} from "../src/AgentDrop.sol";
import {FreeMint} from "../src/FreeMint.sol";
import {TeamVesting} from "../src/TeamVesting.sol";

interface IFactory {
    function getPair(address a, address b) external view returns (address);
    function createPair(address a, address b) external returns (address);
}

interface ScriptVm {
    function startBroadcast() external;
    function stopBroadcast() external;
    function envAddress(string calldata name) external view returns (address);
    function envUint(string calldata name) external view returns (uint256);
}

/// @title Deploy
/// @notice Deploys and wires the whole system on BNB Smart Chain mainnet.
///
/// Dry run (sends nothing):
///   forge script script/Deploy.s.sol --rpc-url <bsc rpc> --sender <deployer address>
/// Real run: add `--account <keystore name> --broadcast`. Use an encrypted
/// keystore (`cast wallet import`); never put a private key in an env var or file.
///
/// Required env (addresses and times only, no secrets):
///   OWNER_MULTISIG  Safe that controls the 48-hour timelock, which owns everything
///   DEV_MULTISIG    Safe that receives the developer revenue
///   SCORER          address allowed to report Arena winners
///   KEEPER          address allowed to run FeeRouter.process
///   START_TIME      mint start, unix seconds
///   DEADLINE        mint end, unix seconds
contract Deploy {
    ScriptVm private constant vm = ScriptVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    // BNB Smart Chain mainnet. Each address is cross-checked in test/fork/Fork.t.sol.
    address public constant USDT = 0x55d398326f99059fF775485246999027B3197955;
    address public constant PANCAKE_V2_ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address public constant PANCAKE_V2_FACTORY = 0xcA143Ce32Fe78f1f7019d7d551a6402fC5350c73;
    address public constant AGENT_ID_REGISTRY = 0x60B9262456dE011F7d15a54CdD8c48bAaa8B022F;
    uint256 public constant PANCAKE_V2_FEE_BPS = 25;

    uint256 public constant MINT_ALLOCATION = 85_000_000_000e18; // 50B minters + 35B liquidity
    uint256 public constant TEAM_ALLOCATION = 7_000_000_000e18; // 7%, vests over 12 months
    uint256 public constant TEAM_VESTING_DURATION = 365 days;
    uint256 public constant DROP_ALLOCATION = 1_000_000_000e18; // 1%, campaign airdrops, 30-day release
    uint256 public constant FREE_MINT_ALLOCATION = 25_000_000e18; // 50,000 AGENX for each of the first 500 agents
    // The remaining 6.975B (Arena rewards reserve) is held by the timelock.

    struct Params {
        address deployer; // whoever sends the transactions
        address ownerMultisig;
        address devMultisig;
        address scorer;
        address keeper;
        uint256 startTime;
        uint256 deadline;
    }

    struct Deployed {
        ArenaToken token;
        AgentIdGate gate;
        address pair;
        Arena arena;
        FairMint fairMint;
        FeeRouter feeRouter;
        Staking staking;
        Timelock timelock;
        TeamVesting vesting;
        AgentDrop drop;
        FreeMint freeMint;
    }

    function run() external returns (Deployed memory d) {
        require(block.chainid == 56, "BNB Smart Chain mainnet only");
        Params memory p = Params({
            deployer: msg.sender,
            ownerMultisig: vm.envAddress("OWNER_MULTISIG"),
            devMultisig: vm.envAddress("DEV_MULTISIG"),
            scorer: vm.envAddress("SCORER"),
            keeper: vm.envAddress("KEEPER"),
            startTime: vm.envUint("START_TIME"),
            deadline: vm.envUint("DEADLINE")
        });
        vm.startBroadcast();
        d = deployAll(p);
        vm.stopBroadcast();
    }

    function deployAll(Params memory p) public returns (Deployed memory d) {
        require(
            p.ownerMultisig != address(0) && p.devMultisig != address(0) && p.scorer != address(0)
                && p.keeper != address(0),
            "zero address param"
        );
        require(p.startTime > block.timestamp && p.deadline > p.startTime, "bad mint window");

        d.token = new ArenaToken(p.deployer);
        d.gate = new AgentIdGate(AGENT_ID_REGISTRY);

        // Create the pool now so it can be flagged for tax before any trading exists.
        d.pair = IFactory(PANCAKE_V2_FACTORY).createPair(address(d.token), USDT);

        // The Arena receives 20% of the raise at launch as its prize pool.
        d.arena =
            new Arena(address(d.token), USDT, address(d.gate), d.pair, p.devMultisig, p.deployer, PANCAKE_V2_FEE_BPS);

        d.fairMint = new FairMint(
            address(d.token),
            USDT,
            address(d.gate),
            d.pair,
            p.devMultisig,
            address(d.arena),
            p.startTime,
            p.deadline,
            PANCAKE_V2_FEE_BPS
        );
        d.feeRouter = new FeeRouter(address(d.token), USDT, d.pair, p.devMultisig, p.deployer, PANCAKE_V2_FEE_BPS);
        d.staking = new Staking(address(d.token), USDT);

        // The first 500 Agent ID wallets get 50,000 AGENX free, over the same window as the paid mint.
        d.freeMint = new FreeMint(address(d.token), address(d.gate), p.startTime, p.deadline);

        // Wire the token.
        d.token.setExempt(address(d.fairMint), true);
        d.token.setExempt(address(d.freeMint), true);
        d.token.setExempt(address(d.arena), true);
        d.token.setFeeRouter(address(d.feeRouter));
        d.token.setPair(d.pair, true);
        d.token.setLauncher(address(d.fairMint));

        // Wire the fee router.
        d.feeRouter.setStaking(address(d.staking));
        d.feeRouter.setKeeper(p.keeper);
        d.arena.setScorer(p.scorer);

        // Governance: the multisig acts only through a 48-hour timelock.
        d.timelock = new Timelock(p.ownerMultisig);
        // Team tokens vest in a straight line for 12 months from the mint deadline.
        d.vesting = new TeamVesting(address(d.token), p.devMultisig, p.deadline, TEAM_VESTING_DURATION);
        // Campaign airdrops: lists are added through the timelock; unclaimed tokens return to it.
        d.drop = new AgentDrop(address(d.token), address(d.gate), address(d.timelock), p.deployer);

        // Distribute supply. No tokens go to a wallet anyone can spend from freely.
        d.token.transfer(address(d.fairMint), MINT_ALLOCATION);
        d.token.transfer(address(d.vesting), TEAM_ALLOCATION);
        d.token.transfer(address(d.drop), DROP_ALLOCATION);
        d.token.transfer(address(d.freeMint), FREE_MINT_ALLOCATION);
        d.token.transfer(address(d.timelock), d.token.balanceOf(p.deployer));

        // The deployer keeps nothing: no balance, no exemption, no ownership.
        d.token.setExempt(p.deployer, false);
        d.token.transferOwnership(address(d.timelock));
        d.feeRouter.transferOwnership(address(d.timelock));
        d.arena.transferOwnership(address(d.timelock));
        d.drop.transferOwnership(address(d.timelock));
        d.timelock.acceptOwnershipOf(address(d.token));
        d.timelock.acceptOwnershipOf(address(d.feeRouter));
        d.timelock.acceptOwnershipOf(address(d.arena));
        d.timelock.acceptOwnershipOf(address(d.drop));
    }
}
