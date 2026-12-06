// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Arena} from "../src/Arena.sol";
import {ArenaToken} from "../src/ArenaToken.sol";
import {MockUSDT, MockGate, MockPair} from "./mocks/Mocks.sol";

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
}

contract ArenaTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    ArenaToken token;
    MockUSDT usdt;
    MockGate gate;
    MockPair pair;
    Arena arena;

    address dev = address(0xD1);
    address scorer = address(0x5C);
    address agentA = address(0xA1);
    address agentB = address(0xA2);
    address agentC = address(0xA3);
    address noId = address(0xA4);
    address backerX = address(0xB1);
    address backerY = address(0xB2);

    uint64 start;
    uint64 end;
    uint256 constant FEE = 100e18;
    uint256 constant POOL = 10_000e18;

    function setUp() public {
        usdt = new MockUSDT();
        gate = new MockGate();
        token = new ArenaToken(address(this));
        pair = new MockPair(address(token), address(usdt));

        // A live, launched market: 1,000,000 tokens against 4,000 USDT.
        token.transfer(address(pair), 1_000_000e18);
        usdt.mint(address(pair), 4_000e18);
        pair.mint(DEAD);
        token.setPair(address(pair), true);
        token.setFeeRouter(address(0xFEE));
        token.setLauncher(address(this));
        token.enableTrading();

        arena = new Arena(address(token), address(usdt), address(gate), address(pair), dev, address(this), 25);
        token.setExempt(address(arena), true);
        arena.setScorer(scorer);
        usdt.mint(address(arena), POOL); // the 20% of the raise

        address[4] memory agents = [agentA, agentB, agentC, noId];
        for (uint256 i; i < agents.length; i++) {
            if (agents[i] != noId) gate.set(agents[i], true);
            usdt.mint(agents[i], 1_000e18);
            vm.prank(agents[i]);
            usdt.approve(address(arena), type(uint256).max);
        }
        address[2] memory backers = [backerX, backerY];
        for (uint256 i; i < backers.length; i++) {
            token.transfer(backers[i], 1_000e18);
            vm.prank(backers[i]);
            token.approve(address(arena), type(uint256).max);
        }

        start = uint64(block.timestamp + 1 hours);
        end = start + 1 days;
    }

    // ---------------------------------------------------------------- rounds

    function test_seedCappedAtTenPercentOfFreePool() public {
        vm.expectRevert(bytes("seed above 10% of pool"));
        arena.createRound(start, end, FEE, 1_000e18 + 1);
        arena.createRound(start, end, FEE, 1_000e18);
        eq(arena.committedUsdt(), 1_000e18, "seed committed");
        eq(arena.freeUsdt(), 9_000e18, "free pool reduced");
        // The next round's cap is 10% of what is left.
        vm.expectRevert(bytes("seed above 10% of pool"));
        arena.createRound(start, end, FEE, 900e18 + 1);
    }

    function test_onlyOwnerCreatesRounds() public {
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", agentA));
        vm.prank(agentA);
        arena.createRound(start, end, FEE, 0);
    }

    function test_enterRules() public {
        uint256 id = arena.createRound(start, end, FEE, 0);

        vm.expectRevert(bytes("no agent id"));
        vm.prank(noId);
        arena.enter(id, address(0));

        vm.expectRevert(bytes("self referral"));
        vm.prank(agentA);
        arena.enter(id, agentA);

        vm.expectRevert(bytes("referrer has no agent id"));
        vm.prank(agentA);
        arena.enter(id, noId);

        vm.prank(agentA);
        arena.enter(id, address(0));
        eq(usdt.balanceOf(agentA), 900e18, "fee paid");

        vm.expectRevert(bytes("already entered"));
        vm.prank(agentA);
        arena.enter(id, address(0));

        vm.warp(start);
        vm.expectRevert(bytes("entries closed"));
        vm.prank(agentB);
        arena.enter(id, address(0));
    }

    function test_referrerIsSetOnceAndKept() public {
        uint256 id1 = arena.createRound(start, end, FEE, 0);
        uint256 id2 = arena.createRound(start, end, FEE, 0);
        vm.startPrank(agentB);
        arena.enter(id1, agentA);
        arena.enter(id2, agentC); // ignored: A is already B's referrer
        vm.stopPrank();
        require(arena.referrerOf(agentB) == agentA, "referrer changed");
        eq(arena.referralPending(id2, agentA), 5e18, "A earns on B's later rounds");
        eq(arena.referralPending(id2, agentC), 0, "C earns nothing");
    }

    // ---------------------------------------------------------------- settle

    function test_fullRoundPaysEveryoneAndBalances() public {
        uint256 id = arena.createRound(start, end, FEE, 500e18);
        vm.prank(agentA);
        arena.enter(id, address(0));
        vm.prank(agentB);
        arena.enter(id, agentA);
        vm.prank(agentC);
        arena.enter(id, agentA);

        vm.prank(backerX);
        arena.back(id, agentA, 300e18);
        vm.startPrank(backerY);
        arena.back(id, agentA, 100e18);
        arena.back(id, agentB, 50e18);
        vm.stopPrank();

        vm.warp(end);
        uint256 supplyBefore = token.totalSupply();
        vm.prank(scorer);
        arena.settle(id, agentA, 0, keccak256("scores"));

        // 300 in fees: 30 dev, 15 burn, 10 referral, 245 + 500 seed = 745 prize.
        eq(usdt.balanceOf(dev), 30e18, "dev 10%");
        require(token.totalSupply() < supplyBefore, "nothing burned");
        // The burn must not touch the 450 tokens backers have locked.
        eq(token.balanceOf(address(arena)), 450e18, "locked backing intact");

        vm.prank(agentA);
        arena.claimAgentPrize(id);
        eq(usdt.balanceOf(agentA), 900e18 + 372.5e18, "agent gets half the prize");

        vm.prank(agentA);
        arena.claimReferral(id);
        eq(usdt.balanceOf(agentA), 900e18 + 372.5e18 + 10e18, "referral: 5% of two entries");

        vm.prank(backerX);
        arena.withdrawBacking(id, agentA);
        eq(usdt.balanceOf(backerX), 279.375e18, "X: 300/400 of backer prize");
        eq(token.balanceOf(backerX), 1_000e18, "X stake returned");

        vm.startPrank(backerY);
        arena.withdrawBacking(id, agentA);
        arena.withdrawBacking(id, agentB);
        vm.stopPrank();
        eq(usdt.balanceOf(backerY), 93.125e18, "Y: 100/400, nothing for backing the loser");
        eq(token.balanceOf(backerY), 1_000e18, "Y stakes returned, including on the loser");

        // Everything owed has been paid; the pool is down by exactly the seed.
        eq(arena.committedUsdt(), 0, "nothing left owed");
        eq(usdt.balanceOf(address(arena)), POOL - 500e18, "pool down by the seed only");
        eq(token.balanceOf(address(arena)), 0, "no tokens left");

        vm.expectRevert(bytes("claimed"));
        vm.prank(agentA);
        arena.claimAgentPrize(id);
        vm.expectRevert(bytes("nothing backed"));
        vm.prank(backerX);
        arena.withdrawBacking(id, agentA);
    }

    function test_winnerWithoutBackersTakesWholePrize() public {
        uint256 id = arena.createRound(start, end, FEE, 0);
        vm.prank(agentA);
        arena.enter(id, address(0));
        vm.prank(agentB);
        arena.enter(id, address(0));
        vm.prank(backerX);
        arena.back(id, agentB, 10e18); // backs the loser only
        vm.warp(end);
        vm.prank(scorer);
        arena.settle(id, agentA, 0, bytes32(0));
        vm.prank(agentA);
        arena.claimAgentPrize(id);
        // 200 fees: 20 dev, 10 burn, no referrer, 170 prize.
        eq(usdt.balanceOf(agentA), 900e18 + 170e18, "whole prize to agent");
    }

    function test_settleGuards() public {
        uint256 id = arena.createRound(start, end, FEE, 0);
        vm.prank(agentA);
        arena.enter(id, address(0));

        vm.warp(end);
        vm.expectRevert(bytes("not scorer"));
        arena.settle(id, agentA, 0, bytes32(0));

        vm.expectRevert(bytes("too few entrants"));
        vm.prank(scorer);
        arena.settle(id, agentA, 0, bytes32(0));

        uint64 s2 = uint64(block.timestamp + 1 hours);
        uint256 id2 = arena.createRound(s2, s2 + 1 days, FEE, 0);
        vm.prank(agentA);
        arena.enter(id2, address(0));
        vm.prank(agentB);
        arena.enter(id2, address(0));

        vm.expectRevert(bytes("round not over"));
        vm.prank(scorer);
        arena.settle(id2, agentA, 0, bytes32(0));

        vm.warp(s2 + 1 days);
        vm.expectRevert(bytes("winner not entered"));
        vm.prank(scorer);
        arena.settle(id2, agentC, 0, bytes32(0));

        vm.expectRevert(bytes("burn slippage"));
        vm.prank(scorer);
        arena.settle(id2, agentA, type(uint256).max, bytes32(0));

        vm.prank(scorer);
        arena.settle(id2, agentA, 0, bytes32(0));
        vm.expectRevert(bytes("not open"));
        vm.prank(scorer);
        arena.settle(id2, agentB, 0, bytes32(0));
    }

    // ---------------------------------------------------------------- cancel

    function test_backingLocksUntilRoundCloses() public {
        uint256 id = arena.createRound(start, end, FEE, 0);
        vm.prank(agentA);
        arena.enter(id, address(0));

        vm.expectRevert(bytes("agent not entered"));
        vm.prank(backerX);
        arena.back(id, agentB, 1e18);

        vm.prank(backerX);
        arena.back(id, agentA, 10e18);
        vm.expectRevert(bytes("round still open"));
        vm.prank(backerX);
        arena.withdrawBacking(id, agentA);

        vm.warp(start);
        vm.expectRevert(bytes("backing closed"));
        vm.prank(backerX);
        arena.back(id, agentA, 1e18);
    }

    function test_thinRoundCanBeCancelledByAnyoneWithFullRefunds() public {
        uint256 id = arena.createRound(start, end, FEE, 500e18);
        vm.prank(agentA);
        arena.enter(id, address(0));
        vm.prank(backerX);
        arena.back(id, agentA, 10e18);

        vm.expectRevert(bytes("cannot cancel yet"));
        vm.prank(noId);
        arena.cancel(id);

        vm.warp(start);
        vm.prank(noId);
        arena.cancel(id);

        vm.prank(agentA);
        arena.refund(id);
        eq(usdt.balanceOf(agentA), 1_000e18, "full refund");
        vm.expectRevert(bytes("nothing to refund"));
        vm.prank(agentA);
        arena.refund(id);

        vm.prank(backerX);
        arena.withdrawBacking(id, agentA);
        eq(token.balanceOf(backerX), 1_000e18, "stake returned");
        eq(usdt.balanceOf(backerX), 0, "no reward on a cancelled round");

        eq(arena.committedUsdt(), 0, "nothing owed");
        eq(arena.freeUsdt(), POOL, "seed back in the pool");
        eq(usdt.balanceOf(dev), 0, "dev earns nothing from a cancelled round");
    }

    function test_unsettledRoundCanBeCancelledAfterGrace() public {
        uint256 id = arena.createRound(start, end, FEE, 0);
        vm.prank(agentA);
        arena.enter(id, address(0));
        vm.prank(agentB);
        arena.enter(id, agentA);

        vm.warp(end + 3 days - 1);
        vm.expectRevert(bytes("cannot cancel yet"));
        vm.prank(noId);
        arena.cancel(id);

        vm.warp(end + 3 days);
        vm.prank(noId);
        arena.cancel(id);
        vm.prank(agentB);
        arena.refund(id);
        eq(usdt.balanceOf(agentB), 1_000e18, "full refund including the referral cut");

        vm.expectRevert(bytes("not settled"));
        vm.prank(agentA);
        arena.claimReferral(id);
        vm.expectRevert(bytes("not open"));
        vm.prank(scorer);
        arena.settle(id, agentA, 0, bytes32(0));
    }

    function test_ownerCanCancelOpenRound() public {
        uint256 id = arena.createRound(start, end, FEE, 0);
        arena.cancel(id);
        vm.expectRevert(bytes("not open"));
        arena.cancel(id);
    }

    function eq(uint256 a, uint256 b, string memory what) private pure {
        require(a == b, string.concat("mismatch: ", what));
    }
}
