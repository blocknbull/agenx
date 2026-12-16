// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ArenaToken} from "../src/ArenaToken.sol";
import {Season2Mint} from "../src/Season2Mint.sol";
import {MockUSDT, MockGate, MockPair} from "./mocks/Mocks.sol";

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
}

contract Season2Test {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;

    ArenaToken token;
    MockUSDT usdt;
    MockGate gate;
    MockPair pair;
    Season2Mint s2;

    address dev = address(0xD1);
    address arena = address(0xA1);
    address reserve = address(0x71);
    address router = address(0xFE);
    address alice = address(0x1001);
    address bob = address(0x1002);
    address carol = address(0x1003); // no Agent ID
    address dave = address(0x1004);

    uint256 start;
    uint256 deadline;

    uint256 constant PRICE = 0.25e18;
    uint256 constant PER_SHARE = 5_000e18;
    uint256 constant LP_PER_SHARE = 3_500e18;
    uint256 constant TOTAL = 20_000;
    uint256 constant FREE = 2;
    uint256 constant CAP = 12_000;
    uint256 constant WEEK = 7 days;
    uint256 constant ROUNDS = 4;

    function setUp() public {
        start = block.timestamp + 1 hours;
        deadline = start + ROUNDS * WEEK;

        usdt = new MockUSDT();
        gate = new MockGate();
        token = new ArenaToken(address(this));
        pair = new MockPair(address(token), address(usdt));

        // A launched token with a small existing pool, as after FairMint.finalize().
        token.setFeeRouter(router);
        token.setPair(address(pair), true);
        token.setLauncher(address(this));
        token.transfer(address(pair), 353_500e18);
        usdt.mint(address(pair), 12e18);
        pair.mint(DEAD);
        token.enableTrading();

        s2 = new Season2Mint(
            address(token),
            address(usdt),
            address(gate),
            address(pair),
            dev,
            arena,
            reserve,
            Season2Mint.Terms(start, WEEK, ROUNDS, PRICE, PER_SHARE, LP_PER_SHARE, TOTAL, FREE, CAP)
        );
        token.setExempt(address(s2), true);
        token.transfer(address(s2), s2.tokensNeeded());

        address[4] memory users = [alice, bob, carol, dave];
        for (uint256 i; i < users.length; i++) {
            usdt.mint(users[i], 10_000e18);
            vm.prank(users[i]);
            usdt.approve(address(s2), type(uint256).max);
        }
        gate.set(alice, true);
        gate.set(bob, true);
        gate.set(dave, true);
        vm.warp(start);
    }

    // ------------------------------------------------------------------ mint

    function test_gateWindowAndCap() public {
        vm.expectRevert(bytes("no agent id"));
        vm.prank(carol);
        s2.mint(1, address(0));

        vm.warp(start - 1);
        vm.expectRevert(bytes("not started"));
        vm.prank(alice);
        s2.mint(1, address(0));

        vm.warp(start);
        vm.startPrank(alice);
        s2.mint(CAP, address(0));
        vm.expectRevert(bytes("agent cap"));
        s2.mint(1, address(0));
        vm.stopPrank();

        vm.warp(deadline);
        vm.expectRevert(bytes("closed"));
        vm.prank(bob);
        s2.mint(1, address(0));
    }

    function test_notFundedBlocksMint() public {
        Season2Mint bare = new Season2Mint(
            address(token),
            address(usdt),
            address(gate),
            address(pair),
            dev,
            arena,
            reserve,
            Season2Mint.Terms(start, WEEK, ROUNDS, PRICE, PER_SHARE, LP_PER_SHARE, TOTAL, FREE, CAP)
        );
        vm.expectRevert(bytes("not funded"));
        vm.prank(alice);
        bare.mint(1, address(0));
    }

    function test_mintPaysDevAndReferrerAtOnce() public {
        vm.prank(alice);
        s2.mint(100, bob); // 25 USDT
        eq(usdt.balanceOf(dev), 3.75e18, "dev 15% at mint");
        eq(usdt.balanceOf(bob), 10_001.25e18, "referrer 5% at mint");
        eq(s2.referralOf(bob), 1.25e18, "referral recorded");
        eq(usdt.balanceOf(address(s2)), 20e18, "80% held for liquidity and Arena");
        eq(token.balanceOf(alice), 0, "tokens wait for the round to settle");
        eq(s2.sharesOf(alice), 100, "shares");

        vm.prank(dave);
        s2.mint(100, address(0)); // no referrer: that 5% stays for liquidity
        eq(usdt.balanceOf(dev), 7.5e18, "dev again");
        eq(usdt.balanceOf(address(s2)), 41.25e18, "85% of the second mint held");
    }

    function test_referrerRules() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("self referral"));
        s2.mint(1, alice);
        vm.expectRevert(bytes("referrer has no agent id"));
        s2.mint(1, carol);
        vm.stopPrank();
    }

    function test_freeShareOncePerAgentAndLimited() public {
        vm.startPrank(alice);
        s2.mintFree();
        vm.expectRevert(bytes("free share taken"));
        s2.mintFree();
        vm.stopPrank();
        vm.prank(bob);
        s2.mintFree();
        vm.expectRevert(bytes("no free shares left"));
        vm.prank(dave);
        s2.mintFree();
        vm.expectRevert(bytes("no agent id"));
        vm.prank(carol);
        s2.mintFree();
    }

    // ---------------------------------------------------------------- rounds

    function test_roundSettlesSplitsAndPays() public {
        vm.prank(alice);
        s2.mint(2_000, bob); // 500 USDT, 25 to bob
        vm.prank(dave);
        s2.mint(2_000, address(0)); // 500 USDT, no referrer
        vm.prank(bob);
        s2.mintFree();

        vm.expectRevert(bytes("round still open"));
        s2.settleRound(0);
        vm.expectRevert(bytes("nothing to claim"));
        vm.prank(alice);
        s2.claim();
        eq(s2.claimable(alice), 0, "nothing claimable during the round");

        vm.warp(start + WEEK); // round 0 is over, the sale is not
        eq(s2.currentRound(), 1, "round 1");
        uint256 lpBefore = pair.balanceOf(DEAD);
        uint256 pairUsdtBefore = usdt.balanceOf(address(pair));
        s2.settleRound(0); // anyone

        // 1,000 raised: 150 dev and 25 referrer already paid, 200 Arena, 625 liquidity.
        eq(usdt.balanceOf(dev), 150e18, "dev");
        eq(usdt.balanceOf(bob), 10_025e18, "referrer");
        eq(usdt.balanceOf(arena), 200e18, "arena");
        eq(usdt.balanceOf(address(pair)) - pairUsdtBefore, 625e18, "lp usdt");
        eq(usdt.balanceOf(address(s2)), 0, "no usdt left");
        require(pair.balanceOf(DEAD) > lpBefore, "lp burned to dead");
        eq(s2.unsettledShares(), 0, "round settled");

        eq(s2.claimable(alice), 2_000 * PER_SHARE, "alice claimable");
        vm.prank(alice);
        s2.claim();
        eq(token.balanceOf(alice), 2_000 * PER_SHARE, "alice tokens");
        vm.expectRevert(bytes("nothing to claim"));
        vm.prank(alice);
        s2.claim();
        vm.prank(bob);
        s2.claim();
        eq(token.balanceOf(bob), PER_SHARE, "bob free share");
        vm.expectRevert(bytes("free share taken"));
        vm.prank(bob);
        s2.mintFree(); // one per Agent ID, even after claiming

        vm.expectRevert(bytes("settled"));
        s2.settleRound(0);
        vm.expectRevert(bytes("sale still open"));
        s2.recover();
    }

    function test_laterRoundIsHeldUntilItEnds() public {
        vm.prank(alice);
        s2.mint(100, address(0)); // round 0
        vm.warp(start + WEEK + 1 days);
        vm.prank(alice);
        s2.mint(200, address(0)); // round 1
        vm.prank(dave);
        s2.mint(50, address(0)); // round 1
        (uint256 sold0,,,) = s2.roundInfo(0);
        (uint256 sold1, uint256 raised1,,) = s2.roundInfo(1);
        eq(sold0, 100, "round 0 sold");
        eq(sold1, 250, "round 1 sold");
        eq(raised1, 250 * PRICE, "round 1 raised");

        s2.settleRound(0);
        vm.expectRevert(bytes("round still open"));
        s2.settleRound(1);
        vm.prank(alice);
        s2.claim();
        eq(token.balanceOf(alice), 100 * PER_SHARE, "only round 0 claimed");
        eq(s2.sharesIn(1, alice), 200, "round 1 still held");
        vm.prank(bob);
        s2.mint(40, address(0)); // minting goes on after a round has been settled and claimed
        vm.prank(bob);
        s2.mintFree();
        // Round 0 held 85 USDT x 100 x 0.25: 20% Arena, the rest liquidity. Round 1's USDT is untouched.
        eq(usdt.balanceOf(address(s2)), (290 * PRICE * 85) / 100, "round 1 usdt held");

        vm.warp(start + 2 * WEEK);
        s2.settleRound(1);
        vm.prank(alice);
        s2.claim();
        eq(token.balanceOf(alice), 300 * PER_SHARE, "both rounds claimed");
        eq(usdt.balanceOf(address(s2)), 0, "no usdt left");
        eq(s2.sharesOf(alice), 300, "cap counts the whole sale");
    }

    function test_emptyRoundNeedsNoSettle() public {
        vm.prank(bob);
        s2.mintFree(); // round 0, nobody pays
        vm.warp(start + WEEK);
        vm.expectRevert(bytes("nothing sold"));
        s2.settleRound(0);
        require(s2.roundClaimable(0), "empty round is claimable once over");
        vm.prank(bob);
        s2.claim();
        eq(token.balanceOf(bob), PER_SHARE, "free share claimed");
    }

    function test_unsoldReturnsToReserveAfterEveryRound() public {
        vm.prank(alice);
        s2.mint(10, address(0)); // round 0
        vm.warp(start + 3 * WEEK);
        vm.prank(dave);
        s2.mint(5, address(0)); // round 3
        vm.prank(bob);
        s2.mintFree();
        vm.expectRevert(bytes("sale still open"));
        s2.recover();
        vm.warp(deadline);
        vm.expectRevert(bytes("closed"));
        vm.prank(bob);
        s2.mint(1, address(0));

        s2.settleRound(0);
        vm.expectRevert(bytes("rounds not settled"));
        s2.recover();
        s2.settleRound(3);
        vm.prank(alice);
        s2.claim(); // claiming before the return must not change what is returned
        uint256 supplyBefore = token.totalSupply();
        s2.recover(); // anyone
        eq(token.balanceOf(address(s2)), 6 * PER_SHARE, "only unclaimed tokens left");
        eq(token.balanceOf(reserve), s2.tokensNeeded() - 16 * PER_SHARE - 15 * LP_PER_SHARE, "unsold back to reserve");
        eq(token.totalSupply(), supplyBefore, "nothing burned");
        vm.expectRevert(bytes("closed"));
        s2.recover();

        vm.prank(dave);
        s2.claim();
        vm.prank(bob);
        s2.claim();
        eq(token.balanceOf(address(s2)), 0, "no tokens left");
        eq(s2.unclaimedTokens(), 0, "nothing owed");
    }

    function test_noFreeSharesWhenNoneOffered() public {
        Season2Mint none = new Season2Mint(
            address(token), address(usdt), address(gate), address(pair), dev, arena, reserve,
            Season2Mint.Terms(start, WEEK, ROUNDS, PRICE, PER_SHARE, LP_PER_SHARE, TOTAL, 0, CAP)
        );
        token.transfer(address(none), none.tokensNeeded());
        vm.expectRevert(bytes("no free shares left"));
        vm.prank(alice);
        none.mintFree();
    }

    function test_selloutEndsEveryRoundAtOnce() public {
        vm.prank(alice);
        s2.mint(12_000, address(0));
        vm.prank(bob);
        s2.mint(8_000, address(0));
        vm.expectRevert(bytes("closed"));
        vm.prank(dave);
        s2.mint(1, address(0));
        require(s2.ended() && s2.roundOver(0) && s2.roundOver(3), "sold out ends the sale");
        s2.settleRound(0);
        s2.recover();
        eq(token.balanceOf(address(s2)), TOTAL * PER_SHARE, "free tokens returned, minters' kept");
        eq(usdt.balanceOf(address(s2)), 0, "no usdt left");
    }

    function test_nothingSoldReturnsTokensButKeepsFreeShares() public {
        vm.prank(bob);
        s2.mintFree();
        vm.warp(deadline);
        uint256 held = token.balanceOf(address(s2));
        s2.recover(); // anyone; no round needs settling
        eq(token.balanceOf(reserve), held - PER_SHARE, "unsold tokens back to reserve");
        vm.prank(bob);
        s2.claim();
        eq(token.balanceOf(bob), PER_SHARE, "free share still claimable");
        eq(token.balanceOf(address(s2)), 0, "no tokens left");
    }

    function test_badRoundsRejected() public {
        vm.expectRevert(bytes("bad rounds"));
        new Season2Mint(
            address(token), address(usdt), address(gate), address(pair), dev, arena, reserve,
            Season2Mint.Terms(start, WEEK, 53, PRICE, PER_SHARE, LP_PER_SHARE, TOTAL, FREE, CAP)
        );
        require(!s2.roundOver(4), "no round past the last");
    }

    function eq(uint256 a, uint256 b, string memory what) private pure {
        require(a == b, what);
    }
}
