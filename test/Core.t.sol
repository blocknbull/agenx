// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ArenaToken} from "../src/ArenaToken.sol";
import {FairMint} from "../src/FairMint.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {MockUSDT, MockGate, MockPair} from "./mocks/Mocks.sol";

/// @dev Foundry cheatcodes, declared inline so the project needs no dependencies.
interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
}

contract CoreTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    ArenaToken token;
    MockUSDT usdt;
    MockGate gate;
    MockPair pair;
    FairMint fair;
    FeeRouter router;

    address dev = address(0xD1);
    address arena = address(0xA1);
    address keeper = address(0xB1);
    address alice = address(0x1001);
    address bob = address(0x1002);
    address carol = address(0x1003); // no Agent ID

    uint256 start;
    uint256 deadline;

    function setUp() public {
        start = block.timestamp + 1 hours;
        deadline = start + 7 days;

        usdt = new MockUSDT();
        gate = new MockGate();
        token = new ArenaToken(address(this));
        pair = new MockPair(address(token), address(usdt));
        fair = new FairMint(
            address(token), address(usdt), address(gate), address(pair), dev, arena, start, deadline, 25
        );
        router = new FeeRouter(address(token), address(usdt), address(pair), dev, address(this), 25);

        token.setExempt(address(fair), true);
        token.setFeeRouter(address(router));
        token.setPair(address(pair), true);
        token.setLauncher(address(fair));
        token.transfer(address(fair), 85_000_000_000e18);
        router.setKeeper(keeper);

        gate.set(alice, true);
        gate.set(bob, true);
        address[3] memory users = [alice, bob, carol];
        for (uint256 i; i < users.length; i++) {
            usdt.mint(users[i], 10_000e18);
            vm.prank(users[i]);
            usdt.approve(address(fair), type(uint256).max);
        }
        vm.warp(start);
    }

    // ------------------------------------------------------------------ mint

    function test_mintRequiresAgentId() public {
        vm.expectRevert(bytes("no agent id"));
        vm.prank(carol);
        fair.mint(1, type(uint256).max);
    }

    function test_mintBeforeStartReverts() public {
        vm.warp(start - 1);
        vm.expectRevert(bytes("not started"));
        vm.prank(alice);
        fair.mint(1, type(uint256).max);
    }

    function test_mintChargesCurveAndDeliversTokens() public {
        vm.prank(alice);
        fair.mint(1_000, 200e18);
        eq(usdt.balanceOf(dev), 20e18, "dev paid on mint");
        eq(usdt.balanceOf(address(fair)), 180e18, "usdt held");
        eq(fair.devPaid(), 20e18, "devPaid");
        eq(token.balanceOf(alice), 5_000_000e18, "tokens delivered");
        eq(fair.sold(), 1_000, "sold");
        eq(fair.raised(), 200e18, "raised");
    }

    function test_costCrossesPriceStep() public view {
        eq(fair.cost(0, 1), 0.2e18, "first share");
        eq(fair.cost(99_950, 100), 50 * 0.2e18 + 50 * 0.201e18, "across a step");
        eq(fair.cost(9_900_000, 1), 0.299e18, "last step");
        eq(fair.cost(9_999_999, 1), 0.299e18, "last share");
        // Full raise: 100 steps of 100,000 shares, 0.200 to 0.299.
        uint256 total;
        for (uint256 s; s < 100; s++) total += fair.cost(s * 100_000, 100_000);
        eq(total, 2_495_000e18, "full raise");
    }

    function test_agentCap() public {
        vm.startPrank(alice);
        fair.mint(1_000, type(uint256).max);
        vm.expectRevert(bytes("agent cap"));
        fair.mint(1, type(uint256).max);
        vm.stopPrank();
    }

    function test_maxCostProtects() public {
        vm.expectRevert(bytes("cost above max"));
        vm.prank(alice);
        fair.mint(1_000, 200e18 - 1);
    }

    function test_tokensLockedBeforeLaunch() public {
        vm.startPrank(alice);
        fair.mint(10, type(uint256).max);
        vm.expectRevert(bytes("not launched"));
        token.transfer(bob, 1e18);
        vm.expectRevert(bytes("not launched"));
        token.transfer(address(pair), 1e18);
        vm.stopPrank();
    }

    // -------------------------------------------------------------- finalize

    function test_cannotFinalizeWhileOpen() public {
        vm.prank(alice);
        fair.mint(100, type(uint256).max);
        vm.expectRevert(bytes("mint still open"));
        fair.finalize();
    }

    function test_cannotFinalizeWithNothingSold() public {
        vm.warp(deadline);
        vm.expectRevert(bytes("nothing sold"));
        fair.finalize();
    }

    function test_finalizeSplitsRaiseAndLaunches() public {
        _launch();

        // 400 USDT raised: 60% LP, 20% arena, 10% dev, 10% buy-and-burn.
        eq(usdt.balanceOf(dev), 40e18, "dev 10%");
        eq(usdt.balanceOf(arena), 80e18, "arena 20%");
        eq(usdt.balanceOf(address(fair)), 0, "no usdt left");
        eq(usdt.balanceOf(address(pair)), 280e18, "LP usdt + buyback usdt");

        // All LP is burned; nobody else holds any.
        eq(pair.balanceOf(DEAD), pair.totalSupply() - 1000, "LP burned");

        // Unsold tokens and the buyback are destroyed.
        eq(token.balanceOf(address(fair)), 0, "no tokens left");
        uint256 unsold = 85_000_000_000e18 - 2_000 * 8_500e18;
        require(token.totalSupply() < 100_000_000_000e18 - unsold, "buyback not burned");
        require(token.balanceOf(address(pair)) < 2_000 * 3_500e18, "buyback did not reduce pool tokens");

        require(token.tradingEnabled(), "trading not enabled");
        require(fair.finalized(), "not finalized");

        vm.expectRevert(bytes("finalized"));
        fair.finalize();
        vm.expectRevert(bytes("closed"));
        vm.prank(alice);
        fair.mint(1, type(uint256).max);
    }

    function test_donationToPairCannotBlockLaunch() public {
        vm.prank(alice);
        fair.mint(100, type(uint256).max);
        vm.prank(carol);
        usdt.transfer(address(pair), 5e18);
        pair.sync();
        vm.warp(deadline);
        fair.finalize();
        require(token.tradingEnabled(), "launch blocked");
    }

    // ------------------------------------------------------------------- tax

    function test_taxOnSellAndBuyOnly() public {
        _launch();

        // Wallet to wallet: no tax.
        vm.prank(alice);
        token.transfer(bob, 1_000e18);
        eq(token.balanceOf(bob), 5_001_000e18, "p2p untaxed");

        // Sell: 3% goes to the fee router.
        uint256 pairBefore = token.balanceOf(address(pair));
        vm.prank(alice);
        token.transfer(address(pair), 1_000e18);
        eq(token.balanceOf(address(router)), 30e18, "sell tax");
        eq(token.balanceOf(address(pair)) - pairBefore, 970e18, "pair receives net");
        pair.sync();

        // Buy: the pair sends 100 tokens, buyer receives 97.
        vm.prank(bob);
        usdt.transfer(address(pair), 10e18);
        uint256 bobBefore = token.balanceOf(bob);
        _swapTokenOut(100e18, bob);
        eq(token.balanceOf(bob) - bobBefore, 97e18, "buy tax");
        eq(token.balanceOf(address(router)), 33e18, "router accrues");
    }

    function test_taxCannotExceedCap() public {
        vm.expectRevert(bytes("above cap"));
        token.setTaxBps(301);
        token.setTaxBps(100);
        eq(token.taxBps(), 100, "lowered");
    }

    function test_adminIsOwnerOnly() public {
        bytes memory notOwner = abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", alice);
        vm.startPrank(alice);
        vm.expectRevert(notOwner);
        token.setTaxBps(0);
        vm.expectRevert(notOwner);
        token.setExempt(alice, true);
        vm.expectRevert(bytes("not launcher"));
        token.enableTrading();
        vm.stopPrank();
        vm.expectRevert(bytes("launcher set"));
        token.setLauncher(alice);
    }

    function test_tokenUsesStandardBalanceAndAllowanceChecks() public {
        // This test contract is the exempt owner and still holds the unallocated supply.
        uint256 mine = token.balanceOf(address(this));
        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientBalance(address,uint256,uint256)", address(this), mine, mine + 1)
        );
        token.transfer(alice, mine + 1);

        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", alice, 0, 1e18)
        );
        vm.prank(alice);
        token.transferFrom(address(this), alice, 1e18);

        vm.expectRevert(abi.encodeWithSignature("ERC20InvalidReceiver(address)", address(0)));
        token.transfer(address(0), 1e18);

        vm.expectRevert(abi.encodeWithSignature("OwnableInvalidOwner(address)", address(0)));
        new ArenaToken(address(0));
    }

    function test_burnAndBurnFromReduceSupplyAndNothingCanMint() public {
        uint256 supply = token.totalSupply();
        eq(supply, token.INITIAL_SUPPLY(), "whole supply minted once");

        token.burn(1_000e18);
        eq(token.totalSupply(), supply - 1_000e18, "burn reduces supply");

        token.approve(alice, 500e18);
        vm.prank(alice);
        token.burnFrom(address(this), 500e18);
        eq(token.totalSupply(), supply - 1_500e18, "burnFrom reduces supply");
        eq(token.allowance(address(this), alice), 0, "allowance spent");

        vm.expectRevert(
            abi.encodeWithSignature("ERC20InsufficientAllowance(address,uint256,uint256)", alice, 0, 1e18)
        );
        vm.prank(alice);
        token.burnFrom(address(this), 1e18);
    }

    function test_taxAppliesThroughTransferFromToo() public {
        _launch();
        vm.prank(alice);
        token.approve(bob, 1_000e18);
        uint256 pairBefore = token.balanceOf(address(pair));
        uint256 routerBefore = token.balanceOf(address(router));
        vm.prank(bob);
        token.transferFrom(alice, address(pair), 1_000e18);
        eq(token.balanceOf(address(router)) - routerBefore, 30e18, "tax on transferFrom");
        eq(token.balanceOf(address(pair)) - pairBefore, 970e18, "pair receives net");
    }

    // ------------------------------------------------------------ fee router

    function test_feeRouterSellsAndSplits() public {
        _launch();
        vm.prank(alice);
        token.transfer(address(pair), 1_000e18);
        pair.sync();

        vm.expectRevert(bytes("not keeper"));
        router.process(type(uint256).max, 0);

        uint256 devBefore = usdt.balanceOf(dev);
        vm.prank(keeper);
        router.process(type(uint256).max, 0);

        uint256 toDev = usdt.balanceOf(dev) - devBefore;
        require(toDev > 0, "dev got nothing");
        uint256 held = router.heldForStakers();
        require(held == toDev || held == toDev + 1, "not a 50/50 split");
        eq(usdt.balanceOf(address(router)), held, "router holds stakers' half");
        eq(token.balanceOf(address(router)), 0, "tax tokens sold");

        // Staking is set once and receives what was held.
        address staking = address(0x57A);
        router.setStaking(staking);
        eq(usdt.balanceOf(staking), held, "flushed to staking");
        eq(router.heldForStakers(), 0, "nothing held");
        vm.expectRevert(bytes("staking set"));
        router.setStaking(address(0x57B));
    }

    function test_feeRouterCooldownAndBatchCap() public {
        _launch();
        // Sell enough that the tax exceeds 0.5% of the pool.
        vm.prank(alice);
        token.transfer(address(pair), 4_000_000e18);
        pair.sync();
        uint256 taxHeld = token.balanceOf(address(router));
        eq(taxHeld, 120_000e18, "tax accrued");

        (uint256 rToken,) = _reserves();
        uint256 cap = (rToken * 50) / 10_000;
        require(cap < taxHeld, "test needs tax above cap");

        vm.prank(keeper);
        router.process(type(uint256).max, 0);
        eq(token.balanceOf(address(router)), taxHeld - cap, "sold only the capped batch");

        vm.expectRevert(bytes("cooldown"));
        vm.prank(keeper);
        router.process(type(uint256).max, 0);

        vm.warp(block.timestamp + 10 minutes);
        vm.expectRevert(bytes("slippage"));
        vm.prank(keeper);
        router.process(type(uint256).max, type(uint256).max);

        vm.prank(keeper);
        router.process(1e18, 0);
        eq(token.balanceOf(address(router)), taxHeld - cap - 1e18, "maxIn respected");
    }

    // --------------------------------------------------------------- helpers

    function _launch() private {
        vm.prank(alice);
        fair.mint(1_000, type(uint256).max);
        vm.prank(bob);
        fair.mint(1_000, type(uint256).max);
        vm.warp(deadline);
        vm.prank(carol); // anyone can finalize
        fair.finalize();
    }

    function _reserves() private view returns (uint256 rToken, uint256 rUsdt) {
        (uint112 r0, uint112 r1,) = pair.getReserves();
        (rToken, rUsdt) = pair.token0() == address(token) ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
    }

    function _swapTokenOut(uint256 out, address to) private {
        if (pair.token0() == address(token)) pair.swap(out, 0, to, "");
        else pair.swap(0, out, to, "");
    }

    function eq(uint256 a, uint256 b, string memory what) private pure {
        require(a == b, string.concat("mismatch: ", what));
    }
}
