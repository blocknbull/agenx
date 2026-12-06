// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Deploy} from "../../script/Deploy.s.sol";
import {ArenaToken} from "../../src/ArenaToken.sol";
import {FairMint} from "../../src/FairMint.sol";
import {FeeRouter} from "../../src/FeeRouter.sol";
import {Staking} from "../../src/Staking.sol";
import {Arena} from "../../src/Arena.sol";
import {Timelock} from "../../src/Timelock.sol";
import {FreeMint} from "../../src/FreeMint.sol";

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
    function skip(bool) external;
}

interface IToken {
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IRouter {
    function factory() external view returns (address);
    function WETH() external view returns (address);
    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory);
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface IFactoryView {
    function getPair(address, address) external view returns (address);
}

interface IRegistry {
    function handleOf(address) external view returns (string memory);
}

/// @notice Runs the real deploy script against live BNB Smart Chain state:
/// real USDT, real PancakeSwap V2, real Agent ID registry.
///   forge test --match-path "test/fork/*" --fork-url <bsc rpc>
/// Skipped automatically when not on a chain-56 fork.
contract ForkTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    // Real Agent ID holders, looked up via agentid.prd.space.id ("alice" and "bob").
    address private constant ALICE = 0xA506ac7069937571DC56C5f8FDa53c4A729456c6;
    address private constant BOB = 0x0d4c837A175F6fe604C690d747BE34396592f85f;

    address private trader = address(0xCA401);
    address private dev = address(0xD1D1);
    address private scorer = address(0x5C5C);
    address private keeper = address(0xB1B1);

    Deploy private deploy;
    Deploy.Deployed private d;
    IToken private usdt;
    IRouter private router;
    uint256 private start;
    uint256 private deadline;

    function test_fullLifecycleOnMainnetFork() public {
        if (block.chainid != 56) {
            vm.skip(true);
            return;
        }
        _deploy();
        _checkAddressBook();
        _checkDeployState();
        _fund();
        _mintAndLaunch();
        _tradeThroughRealRouter();
        _processTaxAndStake();
        _arenaRound();
    }

    function _deploy() private {
        deploy = new Deploy();
        usdt = IToken(deploy.USDT());
        router = IRouter(deploy.PANCAKE_V2_ROUTER());
        start = block.timestamp + 1 hours;
        deadline = start + 7 days;
        d = deploy.deployAll(
            Deploy.Params({
                deployer: address(deploy),
                ownerMultisig: address(this),
                devMultisig: dev,
                scorer: scorer,
                keeper: keeper,
                startTime: start,
                deadline: deadline
            })
        );
    }

    function _checkAddressBook() private view {
        require(router.factory() == deploy.PANCAKE_V2_FACTORY(), "factory constant != router.factory()");
        require(_same(usdt.symbol(), "USDT"), "USDT constant is not USDT");
        require(_same(IToken(deploy.AGENT_ID_REGISTRY()).name(), "SPACE ID Agent ID"), "registry constant wrong");
        require(_same(IRegistry(deploy.AGENT_ID_REGISTRY()).handleOf(ALICE), "alice"), "alice is not a holder");
        require(_same(IRegistry(deploy.AGENT_ID_REGISTRY()).handleOf(BOB), "bob"), "bob is not a holder");
        require(
            IFactoryView(deploy.PANCAKE_V2_FACTORY()).getPair(address(d.token), address(usdt)) == d.pair,
            "pair mismatch"
        );
    }

    function _checkDeployState() private {
        ArenaToken token = d.token;
        require(_same(token.symbol(), "AGENX"), "symbol");
        require(token.balanceOf(address(d.fairMint)) == 85_000_000_000e18, "mint allocation");
        require(token.balanceOf(address(d.vesting)) == 7_000_000_000e18, "team vesting allocation");
        require(token.balanceOf(address(d.timelock)) == 6_975_000_000e18, "timelock allocation");
        require(token.balanceOf(address(d.freeMint)) == 25_000_000e18, "free mint allocation");
        require(token.isExempt(address(d.freeMint)), "free mint not exempt");
        require(address(d.freeMint.gate()) == address(d.gate), "free mint gate");
        require(d.freeMint.startTime() == start && d.freeMint.deadline() == deadline, "free mint window");
        require(token.balanceOf(address(d.drop)) == 1_000_000_000e18, "airdrop pool");
        require(d.drop.owner() == address(d.timelock) && d.drop.reserve() == address(d.timelock), "airdrop not wired");
        require(address(d.drop.gate()) == address(d.gate), "airdrop gate");
        require(token.balanceOf(address(this)) == 0, "multisig holds tokens");
        require(token.balanceOf(address(deploy)) == 0, "deployer kept tokens");
        require(!token.isExempt(address(deploy)), "deployer still exempt");
        require(token.isPair(d.pair), "pair not flagged");
        require(token.launcher() == address(d.fairMint), "launcher");
        require(d.feeRouter.staking() == address(d.staking), "staking not wired");
        require(d.feeRouter.keeper() == keeper, "keeper");

        // The timelock already owns everything; the multisig only administers the timelock.
        address tl = address(d.timelock);
        require(token.owner() == tl && d.feeRouter.owner() == tl && d.arena.owner() == tl, "timelock is not owner");
        require(d.timelock.admin() == address(this), "multisig is not timelock admin");
        require(d.vesting.beneficiary() == dev && d.vesting.start() == deadline, "vesting misconfigured");
        require(token.isExempt(address(d.arena)) && d.arena.scorer() == scorer, "arena not wired");
    }

    function _fund() private {
        // Borrow real USDT from the USDT/WBNB pool for the test accounts.
        address whale = IFactoryView(deploy.PANCAKE_V2_FACTORY()).getPair(address(usdt), router.WETH());
        address[3] memory users = [ALICE, BOB, trader];
        for (uint256 i; i < users.length; i++) {
            vm.prank(whale);
            usdt.transfer(users[i], 1_000e18);
        }
    }

    function _mintAndLaunch() private {
        FairMint fair = d.fairMint;
        vm.warp(start);

        vm.startPrank(trader); // has USDT but no Agent ID
        usdt.approve(address(fair), type(uint256).max);
        vm.expectRevert(bytes("no agent id"));
        fair.mint(1, type(uint256).max);
        vm.expectRevert(bytes("no agent id"));
        d.freeMint.mint();
        vm.stopPrank();

        // A real Agent ID holder takes the free 50,000 AGENX: no USDT, no approval.
        uint256 aliceUsdt = usdt.balanceOf(ALICE);
        vm.startPrank(ALICE);
        d.freeMint.mint();
        vm.expectRevert(bytes("already minted"));
        d.freeMint.mint();
        vm.stopPrank();
        require(d.token.balanceOf(ALICE) == 50_000e18, "free allocation not delivered");
        require(usdt.balanceOf(ALICE) == aliceUsdt, "free mint took USDT");
        require(d.freeMint.minted() == 1 && d.freeMint.remaining() == 499, "free mint count");

        uint256 devBefore = usdt.balanceOf(dev);
        address[2] memory agents = [ALICE, BOB];
        for (uint256 i; i < agents.length; i++) {
            vm.startPrank(agents[i]);
            usdt.approve(address(fair), type(uint256).max);
            fair.mint(1_000, type(uint256).max);
            vm.stopPrank();
            require(d.token.balanceOf(agents[i]) >= 5_000_000e18, "tokens not delivered");
        }
        require(usdt.balanceOf(dev) - devBefore == 40e18, "dev not paid on mint");

        vm.warp(deadline);
        // Free allocations nobody took are burned; the paid mint's numbers below are unchanged by them.
        d.freeMint.burnUnclaimed();
        require(d.token.balanceOf(address(d.freeMint)) == 0, "free mint not emptied");
        fair.finalize(); // real pair.mint and real pair.swap; a wrong swap fee would revert here

        require(d.token.tradingEnabled(), "trading not enabled");
        require(usdt.balanceOf(address(d.arena)) == 80e18, "arena 20%");
        require(usdt.balanceOf(address(fair)) == 0, "usdt left in mint");
        require(d.token.balanceOf(address(fair)) == 0, "tokens left in mint");
        IToken lp = IToken(d.pair);
        require(lp.balanceOf(DEAD) == lp.totalSupply() - 1000, "LP not fully burned");
        require(usdt.balanceOf(d.pair) == 280e18, "pool usdt");
    }

    function _tradeThroughRealRouter() private {
        ArenaToken token = d.token;
        address[] memory buy = new address[](2);
        buy[0] = address(usdt);
        buy[1] = address(token);
        address[] memory sell = new address[](2);
        sell[0] = address(token);
        sell[1] = address(usdt);

        vm.startPrank(trader);
        usdt.approve(address(router), type(uint256).max);
        token.approve(address(router), type(uint256).max);

        // Buy: trader receives the router's quote minus exactly 3%.
        uint256 quote = router.getAmountsOut(10e18, buy)[1];
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(10e18, 0, buy, trader, block.timestamp);
        uint256 bought = token.balanceOf(trader);
        uint256 buyTax = (quote * 300) / 10_000;
        require(bought == quote - buyTax, "buy tax is not 3%");
        require(token.balanceOf(address(d.feeRouter)) == buyTax, "buy tax not routed");

        // Sell: 3% of the amount sold goes to the fee router.
        uint256 usdtBefore = usdt.balanceOf(trader);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(bought, 0, sell, trader, block.timestamp);
        require(token.balanceOf(address(d.feeRouter)) == buyTax + (bought * 300) / 10_000, "sell tax not routed");
        require(usdt.balanceOf(trader) > usdtBefore, "sell paid nothing");
        vm.stopPrank();

        // Wallet to wallet stays untaxed.
        vm.prank(ALICE);
        token.transfer(trader, 1_000e18);
        require(token.balanceOf(trader) == 1_000e18, "p2p transfer taxed");
    }

    function _processTaxAndStake() private {
        FeeRouter fr = d.feeRouter;
        Staking staking = d.staking;
        ArenaToken token = d.token;

        // Make the tax worth more than the staking threshold: a 300 USDT buy.
        address[] memory buy = new address[](2);
        buy[0] = address(usdt);
        buy[1] = address(token);
        vm.prank(trader);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(300e18, 0, buy, trader, block.timestamp);

        vm.startPrank(ALICE);
        token.approve(address(staking), type(uint256).max);
        staking.stake(10_000e18);
        vm.stopPrank();

        uint256 devBefore = usdt.balanceOf(dev);
        uint256 total;
        // Each run sells at most 0.5% of the pool, so clearing the tax takes a few runs.
        for (uint256 i; i < 10 && token.balanceOf(address(fr)) != 0; i++) {
            vm.prank(keeper);
            fr.process(type(uint256).max, 0); // real pair.swap, selling tax for USDT
            vm.warp(block.timestamp + 10 minutes);
        }
        total = usdt.balanceOf(dev) - devBefore;
        require(total > 0, "dev earned nothing from tax");
        uint256 toStaking = usdt.balanceOf(address(staking));
        require(toStaking >= total && toStaking <= total + 3, "tax not split 50/50");
        require(toStaking >= 1e18, "test needs at least 1 USDT of staking rewards");

        staking.sync();
        vm.warp(block.timestamp + 7 days);
        uint256 before = usdt.balanceOf(ALICE);
        vm.prank(ALICE);
        uint256 claimed = staking.claim();
        require(usdt.balanceOf(ALICE) - before == claimed, "claim not paid in real USDT");
        require(claimed > (toStaking * 99) / 100 && claimed <= toStaking, "sole staker did not earn the stream");
    }

    function _arenaRound() private {
        Arena a = d.arena;
        ArenaToken token = d.token;
        // Rounds are created through the timelock: queued now, live 48 hours later.
        uint64 s = uint64(block.timestamp + 48 hours + 1 hours);
        bytes memory data = abi.encodeCall(Arena.createRound, (s, s + 1 days, 10e18, 8e18)); // seed: 10% of the pool
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", address(this)));
        a.createRound(s, s + 1 days, 10e18, 8e18); // the multisig cannot skip the delay
        d.timelock.queue(address(a), 0, data, bytes32(0));
        vm.warp(block.timestamp + 48 hours);
        d.timelock.execute(address(a), 0, data, bytes32(0));
        uint256 id = a.roundCount();

        vm.startPrank(ALICE);
        usdt.approve(address(a), type(uint256).max);
        a.enter(id, address(0));
        vm.stopPrank();
        vm.startPrank(BOB);
        usdt.approve(address(a), type(uint256).max);
        a.enter(id, ALICE);
        vm.stopPrank();
        vm.startPrank(trader);
        token.approve(address(a), type(uint256).max);
        a.back(id, BOB, 500e18);
        vm.stopPrank();

        vm.warp(s + 1 days);
        uint256 devBefore = usdt.balanceOf(dev);
        uint256 supplyBefore = token.totalSupply();
        vm.prank(scorer);
        a.settle(id, BOB, 0, keccak256("scores")); // real pair.swap for the buy-and-burn

        // 20 in fees: 2 dev, 1 burn, 0.5 referral, 16.5 + 8 seed = 24.5 prize, split evenly.
        require(usdt.balanceOf(dev) - devBefore == 2e18, "arena dev cut");
        require(token.totalSupply() < supplyBefore, "arena burned nothing");
        require(token.balanceOf(address(a)) == 500e18, "locked backing touched by the burn");

        uint256 bobBefore = usdt.balanceOf(BOB);
        vm.prank(BOB);
        a.claimAgentPrize(id);
        require(usdt.balanceOf(BOB) - bobBefore == 12.25e18, "agent prize");

        uint256 traderUsdt = usdt.balanceOf(trader);
        uint256 traderTokens = token.balanceOf(trader);
        vm.prank(trader);
        a.withdrawBacking(id, BOB);
        require(usdt.balanceOf(trader) - traderUsdt == 12.25e18, "backer prize");
        require(token.balanceOf(trader) - traderTokens == 500e18, "backing not returned in full");

        uint256 aliceBefore = usdt.balanceOf(ALICE);
        vm.prank(ALICE);
        a.claimReferral(id);
        require(usdt.balanceOf(ALICE) - aliceBefore == 0.5e18, "referral");
        require(a.committedUsdt() == 0, "arena still owes funds");
    }

    function _same(string memory a, string memory b) private pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
