// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AgentDrop} from "../src/AgentDrop.sol";
import {MockUSDT, MockGate} from "./mocks/Mocks.sol";

interface Vm {
    function prank(address) external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
}

/// Any ERC-20 with a trading switch stands in for AGENX.
contract MockDropToken is MockUSDT {
    bool public tradingEnabled;

    function setTrading(bool on) external {
        tradingEnabled = on;
    }
}

contract AgentDropTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MockDropToken token;
    MockGate gate;
    AgentDrop drop;
    address reserve = address(0x7E5E);
    address alice = address(0xA11);
    address bob = address(0xB0B);
    address carol = address(0xCA1); // on the list, no Agent ID
    address dave = address(0xDA7E);

    uint256 constant POOL = 10_000_000e18;
    bytes32 root;
    bytes32[4] leaves;

    function setUp() public {
        vm.warp(1_800_000_000);
        token = new MockDropToken();
        gate = new MockGate();
        drop = new AgentDrop(address(token), address(gate), reserve, address(this));
        token.mint(address(drop), POOL);
        gate.set(alice, true);
        gate.set(bob, true);
        gate.set(dave, true);

        leaves[0] = leaf(alice, 1_000e18);
        leaves[1] = leaf(bob, 2_000e18);
        leaves[2] = leaf(carol, 500e18);
        leaves[3] = leaf(dave, 700e18);
        root = hashPair(hashPair(leaves[0], leaves[1]), hashPair(leaves[2], leaves[3]));
    }

    // ---------------------------------------------------------------- helpers

    function leaf(address a, uint256 amount) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(a, amount))));
    }

    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function proof(uint256 i) internal view returns (bytes32[] memory p) {
        p = new bytes32[](2);
        p[0] = leaves[i ^ 1];
        p[1] = i < 2 ? hashPair(leaves[2], leaves[3]) : hashPair(leaves[0], leaves[1]);
    }

    function eq(uint256 a, uint256 b, string memory what) internal pure {
        require(a == b, what);
    }

    function addTestDrop() internal returns (uint256) {
        return drop.addDrop(root, 4_200e18, uint64(block.timestamp));
    }

    // ------------------------------------------------------------------ tests

    function test_nothingBeforeTradingOpens() public {
        uint256 id = addTestDrop();
        vm.expectRevert(bytes("trading not open"));
        vm.prank(alice);
        drop.claim(id, 1_000e18, proof(0));
    }

    function test_releasesInAStraightLineOver30Days() public {
        uint256 id = addTestDrop();
        token.setTrading(true);
        vm.warp(block.timestamp + 15 days);
        vm.prank(alice);
        uint256 paid = drop.claim(id, 1_000e18, proof(0));
        eq(paid, 500e18, "half after 15 days");
        eq(token.balanceOf(alice), 500e18, "alice balance");

        vm.warp(block.timestamp + 15 days);
        vm.prank(alice);
        eq(drop.release(id), 500e18, "rest after 30 days");
        eq(token.balanceOf(alice), 1_000e18, "alice has all");

        vm.expectRevert(bytes("nothing vested yet"));
        vm.prank(alice);
        drop.release(id);
    }

    function test_claimBeforeStartPaysLater() public {
        uint256 id = drop.addDrop(root, 4_200e18, uint64(block.timestamp + 10 days));
        token.setTrading(true);
        vm.prank(bob);
        eq(drop.claim(id, 2_000e18, proof(1)), 0, "nothing before start");
        vm.warp(block.timestamp + 10 days + 3 days);
        vm.prank(bob);
        eq(drop.release(id), 200e18, "3 of 30 days");
    }

    function test_agentIdRequired() public {
        uint256 id = addTestDrop();
        token.setTrading(true);
        vm.expectRevert(bytes("no agent id"));
        vm.prank(carol);
        drop.claim(id, 500e18, proof(2));
    }

    function test_wrongAmountOrWrongWalletFails() public {
        uint256 id = addTestDrop();
        token.setTrading(true);
        vm.expectRevert(bytes("not on the list"));
        vm.prank(alice);
        drop.claim(id, 2_000e18, proof(0));
        vm.expectRevert(bytes("not on the list"));
        vm.prank(dave);
        drop.claim(id, 1_000e18, proof(0));
    }

    function test_cannotClaimTwice() public {
        uint256 id = addTestDrop();
        token.setTrading(true);
        vm.warp(block.timestamp + 1 days);
        vm.prank(alice);
        drop.claim(id, 1_000e18, proof(0));
        vm.expectRevert(bytes("already claimed"));
        vm.prank(alice);
        drop.claim(id, 1_000e18, proof(0));
    }

    function test_ownerCannotPromiseMoreThanThePool() public {
        drop.addDrop(root, 9_000_000e18, uint64(block.timestamp));
        eq(drop.available(), 1_000_000e18, "1M left");
        vm.expectRevert(bytes("pool too small"));
        drop.addDrop(root, 1_000_001e18, uint64(block.timestamp));
        drop.addDrop(root, 1_000_000e18, uint64(block.timestamp));
        eq(drop.available(), 0, "fully promised");
    }

    function test_onlyOwnerAddsDrops() public {
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", alice));
        vm.prank(alice);
        drop.addDrop(root, 1e18, uint64(block.timestamp));
    }

    function test_unclaimedReturnsToReserveAfter90Days() public {
        uint256 id = addTestDrop();
        token.setTrading(true);
        vm.warp(block.timestamp + 40 days);
        vm.prank(alice);
        drop.claim(id, 1_000e18, proof(0)); // fully vested, paid in full

        vm.expectRevert(bytes("claim window open"));
        drop.sweep(id);

        vm.warp(block.timestamp + 51 days); // 91 days after start
        vm.expectRevert(bytes("claim window closed"));
        vm.prank(bob);
        drop.claim(id, 2_000e18, proof(1));

        eq(drop.sweep(id), 3_200e18, "bob, carol and dave unclaimed");
        eq(token.balanceOf(reserve), 3_200e18, "back to reserve");
        eq(drop.outstanding(), 0, "nothing promised");
        eq(drop.available(), POOL - 4_200e18, "pool accounting");

        vm.expectRevert(bytes("already swept"));
        drop.sweep(id);
    }

    /// The root and proof below were produced by airdrop/build_list.py for the same four
    /// wallets and amounts; if the script and the contract ever disagree, this fails.
    function test_rootAndProofFromBuilderScriptWork() public {
        require(root == 0x6bf6c696ebc0e1adcab5df0dade0842d63389c6a519341b32cc07523742ff21c, "builder root differs");
        bytes32[] memory p = new bytes32[](2);
        p[0] = 0x1ffd36cce091e06d3228f3c63bbd1e312ce8c448ae06b36d83945d6a4cec1d8e;
        p[1] = 0x0194b8db9ce392d0b16f5096c21ccd76e160e5987b4f618853665f914f75a6b0;
        uint256 id = drop.addDrop(0x6bf6c696ebc0e1adcab5df0dade0842d63389c6a519341b32cc07523742ff21c, 4_200e18, uint64(block.timestamp));
        token.setTrading(true);
        vm.warp(block.timestamp + 30 days);
        vm.prank(alice);
        eq(drop.claim(id, 1_000e18, p), 1_000e18, "claim with the script's proof");
    }

    function test_vestingContinuesAfterSweep() public {
        uint256 id = addTestDrop();
        token.setTrading(true);
        vm.warp(block.timestamp + 6 days);
        vm.prank(dave);
        eq(drop.claim(id, 700e18, proof(3)), 140e18, "6 of 30 days");
        vm.warp(block.timestamp + 85 days);
        drop.sweep(id);
        vm.prank(dave);
        eq(drop.release(id), 560e18, "the rest of dave's grant");
    }
}
