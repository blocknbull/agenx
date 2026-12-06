// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ArenaToken} from "../src/ArenaToken.sol";
import {FreeMint} from "../src/FreeMint.sol";
import {MockGate} from "./mocks/Mocks.sol";

interface Vm {
    function prank(address) external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
}

contract FreeMintTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    ArenaToken token;
    MockGate gate;
    FreeMint free;

    address alice = address(0x1001);
    address bob = address(0x1002);
    address carol = address(0x1003); // no Agent ID

    uint256 constant POOL = 25_000_000e18;
    uint256 start;
    uint256 deadline;

    function setUp() public {
        start = block.timestamp + 1 hours;
        deadline = start + 7 days;
        gate = new MockGate();
        token = new ArenaToken(address(this));
        free = new FreeMint(address(token), address(gate), start, deadline);
        // Exactly as the deploy script does it: exempt, then fund.
        token.setExempt(address(free), true);
        token.transfer(address(free), POOL);
        gate.set(alice, true);
        gate.set(bob, true);
        vm.warp(start);
    }

    function eq(uint256 a, uint256 b, string memory what) internal pure {
        require(a == b, what);
    }

    function agent(uint256 i) internal pure returns (address) {
        return address(uint160(0x100000 + i));
    }

    // ------------------------------------------------------------------ mint

    function test_poolCoversExactly500Agents() public view {
        eq(free.MAX_AGENTS() * free.TOKENS_PER_AGENT(), POOL, "pool size");
        eq(free.remaining(), 500, "remaining at start");
    }

    function test_mintBeforeStartReverts() public {
        vm.warp(start - 1);
        vm.expectRevert(bytes("not started"));
        vm.prank(alice);
        free.mint();
    }

    function test_mintRequiresAgentId() public {
        vm.expectRevert(bytes("no agent id"));
        vm.prank(carol);
        free.mint();
    }

    function test_mintDelivers50000TokensForNoPayment() public {
        vm.prank(alice);
        free.mint();
        eq(token.balanceOf(alice), 50_000e18, "alice tokens");
        eq(free.minted(), 1, "minted");
        eq(free.remaining(), 499, "remaining");
        require(free.hasMinted(alice), "hasMinted");
        eq(token.balanceOf(address(free)), POOL - 50_000e18, "pool after");
    }

    function test_oneMintPerWallet() public {
        vm.prank(alice);
        free.mint();
        vm.expectRevert(bytes("already minted"));
        vm.prank(alice);
        free.mint();
        vm.prank(bob);
        free.mint();
        eq(free.minted(), 2, "two wallets");
    }

    function test_freeTokensStayLockedUntilLaunch() public {
        vm.prank(alice);
        free.mint();
        vm.expectRevert(bytes("not launched"));
        vm.prank(alice);
        token.transfer(bob, 1e18);
    }

    function test_stopsAfter500Agents() public {
        for (uint256 i; i < 500; i++) {
            gate.set(agent(i), true);
            vm.prank(agent(i));
            free.mint();
        }
        eq(free.minted(), 500, "minted");
        eq(free.remaining(), 0, "remaining");
        eq(token.balanceOf(address(free)), 0, "pool emptied exactly");
        eq(token.balanceOf(agent(499)), 50_000e18, "last agent paid");

        vm.expectRevert(bytes("all taken"));
        vm.prank(alice);
        free.mint();
    }

    function test_mintAfterDeadlineReverts() public {
        vm.warp(deadline);
        vm.expectRevert(bytes("closed"));
        vm.prank(alice);
        free.mint();
    }

    // ------------------------------------------------------------------ burn

    function test_burnOnlyAfterDeadline() public {
        vm.expectRevert(bytes("mint still open"));
        free.burnUnclaimed();
        vm.warp(deadline - 1);
        vm.expectRevert(bytes("mint still open"));
        free.burnUnclaimed();
    }

    function test_burnDestroysWhatNobodyTook() public {
        vm.prank(alice);
        free.mint();
        vm.prank(bob);
        free.mint();
        uint256 supplyBefore = token.totalSupply();

        vm.warp(deadline);
        vm.prank(carol); // anyone may call
        free.burnUnclaimed();

        eq(token.balanceOf(address(free)), 0, "pool emptied");
        eq(token.totalSupply(), supplyBefore - (POOL - 100_000e18), "supply reduced by the unclaimed amount");
        eq(token.balanceOf(alice), 50_000e18, "claimed tokens untouched");

        vm.expectRevert(bytes("nothing left"));
        free.burnUnclaimed();
    }

    function test_nothingToBurnWhenAllTaken() public {
        for (uint256 i; i < 500; i++) {
            gate.set(agent(i), true);
            vm.prank(agent(i));
            free.mint();
        }
        vm.warp(deadline);
        vm.expectRevert(bytes("nothing left"));
        free.burnUnclaimed();
    }

    // ----------------------------------------------------------- constructor

    function test_constructorRejectsBadInput() public {
        vm.expectRevert(bytes("zero address"));
        new FreeMint(address(0), address(gate), start, deadline);
        vm.expectRevert(bytes("zero address"));
        new FreeMint(address(token), address(0), start, deadline);
        vm.expectRevert(bytes("bad window"));
        new FreeMint(address(token), address(gate), deadline, deadline);
    }
}
