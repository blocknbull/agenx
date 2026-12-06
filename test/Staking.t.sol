// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Staking} from "../src/Staking.sol";
import {AgentIdGate} from "../src/AgentIdGate.sol";
import {MockUSDT} from "./mocks/Mocks.sol";

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
}

contract MockRegistry {
    mapping(address => string) public handleOf;

    function set(address owner, string calldata handle) external {
        handleOf[owner] = handle;
    }
}

/// A hostile token that calls back into the staking contract while it is being paid out.
contract ReentrantToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    Staking public target;

    function arm(Staking target_) external {
        target = target_;
    }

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
        if (address(target) != address(0)) target.claim();
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract StakingTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MockUSDT token; // any plain ERC-20 stands in for the staked token
    MockUSDT usdt;
    Staking staking;

    address alice = address(0x1001);
    address bob = address(0x1002);
    address feeRouter = address(0xFEE);

    function setUp() public {
        token = new MockUSDT();
        usdt = new MockUSDT();
        staking = new Staking(address(token), address(usdt));
        address[2] memory users = [alice, bob];
        for (uint256 i; i < users.length; i++) {
            token.mint(users[i], 1_000e18);
            vm.prank(users[i]);
            token.approve(address(staking), type(uint256).max);
        }
        usdt.mint(feeRouter, 1_000_000e18);
    }

    function test_reentryDuringAPayoutIsBlocked() public {
        ReentrantToken evil = new ReentrantToken();
        Staking s = new Staking(address(evil), address(usdt));
        evil.mint(alice, 100e18);
        vm.startPrank(alice);
        evil.approve(address(s), type(uint256).max);
        s.stake(100e18);
        vm.stopPrank();

        evil.arm(s);
        vm.expectRevert(abi.encodeWithSignature("ReentrancyGuardReentrantCall()"));
        vm.prank(alice);
        s.unstake(10e18);
        require(s.stakedOf(alice) == 100e18, "stake untouched");
    }

    function _pay(uint256 amount) private {
        vm.prank(feeRouter);
        usdt.transfer(address(staking), amount);
    }

    function test_soleStakerEarnsEverythingOverSevenDays() public {
        vm.prank(alice);
        staking.stake(100e18);
        _pay(700e18);
        staking.sync();

        vm.warp(block.timestamp + 1 days);
        near(staking.earned(alice), 100e18, "one day");

        vm.warp(block.timestamp + 6 days);
        near(staking.earned(alice), 700e18, "full period");

        vm.warp(block.timestamp + 30 days);
        near(staking.earned(alice), 700e18, "nothing after the period");

        vm.prank(alice);
        uint256 got = staking.claim();
        near(got, 700e18, "claimed");
        eq(usdt.balanceOf(alice), got, "usdt received");
        eq(staking.earned(alice), 0, "nothing left");
    }

    function test_splitIsProRata() public {
        vm.prank(alice);
        staking.stake(300e18);
        vm.prank(bob);
        staking.stake(100e18);
        _pay(400e18);
        staking.sync();
        vm.warp(block.timestamp + 7 days);
        near(staking.earned(alice), 300e18, "alice 75%");
        near(staking.earned(bob), 100e18, "bob 25%");
    }

    function test_lateStakerGetsNoPastRewards() public {
        vm.prank(alice);
        staking.stake(100e18);
        _pay(700e18);
        staking.sync();
        vm.warp(block.timestamp + 7 days);

        vm.prank(bob);
        staking.stake(100e18);
        vm.warp(block.timestamp + 7 days);
        eq(staking.earned(bob), 0, "bob earned nothing");
        near(staking.earned(alice), 700e18, "alice kept all");
    }

    function test_stakeAndRunAroundPayoutEarnsAlmostNothing() public {
        vm.prank(alice);
        staking.stake(100e18);
        // Bob stakes right before a payout and leaves 10 minutes later.
        vm.prank(bob);
        staking.stake(100e18);
        _pay(700e18);
        staking.sync();
        vm.warp(block.timestamp + 10 minutes);
        vm.prank(bob);
        staking.exit();
        require(usdt.balanceOf(bob) < 0.5e18, "run-through earned too much");
        eq(token.balanceOf(bob), 1_000e18, "bob got his tokens back");
    }

    function test_streamPausesWhileNobodyIsStaked() public {
        _pay(700e18);
        staking.sync(); // arrives before anyone stakes
        vm.warp(block.timestamp + 30 days);

        vm.prank(alice);
        staking.stake(100e18);
        eq(staking.earned(alice), 0, "no instant windfall");
        vm.warp(block.timestamp + 7 days);
        near(staking.earned(alice), 700e18, "full amount still paid out");
    }

    function test_newRewardExtendsStream() public {
        vm.prank(alice);
        staking.stake(100e18);
        _pay(700e18);
        staking.sync();
        vm.warp(block.timestamp + 3.5 days);
        _pay(350e18);
        staking.sync();
        vm.warp(block.timestamp + 7 days);
        near(staking.earned(alice), 1_050e18, "both payouts earned");
    }

    function test_smallArrivalsWaitUntilThreshold() public {
        vm.prank(alice);
        staking.stake(100e18);
        _pay(0.4e18);
        staking.sync();
        eq(staking.rewardRate(), 0, "below threshold, not scheduled");
        _pay(0.6e18);
        staking.sync();
        require(staking.rewardRate() > 0, "scheduled once threshold reached");
    }

    function test_unstakeReturnsTokensAndKeepsRewards() public {
        vm.startPrank(alice);
        staking.stake(100e18);
        vm.stopPrank();
        _pay(700e18);
        staking.sync();
        vm.warp(block.timestamp + 7 days);

        vm.startPrank(alice);
        staking.unstake(100e18);
        eq(token.balanceOf(alice), 1_000e18, "tokens back");
        near(staking.earned(alice), 700e18, "rewards kept after unstake");
        vm.expectRevert(bytes("balance"));
        staking.unstake(1);
        staking.claim();
        vm.stopPrank();
        near(usdt.balanceOf(alice), 700e18, "claimed after unstake");
    }

    function test_solvent_claimsNeverExceedBalance() public {
        vm.prank(alice);
        staking.stake(123e18);
        vm.prank(bob);
        staking.stake(456e18);
        _pay(1_000e18 + 7);
        staking.sync();
        vm.warp(block.timestamp + 2 days);
        _pay(333e18 + 3);
        vm.prank(bob);
        staking.exit();
        vm.warp(block.timestamp + 10 days);
        vm.prank(alice);
        staking.exit();
        uint256 paid = usdt.balanceOf(alice) + usdt.balanceOf(bob);
        require(paid <= 1_333e18 + 10, "paid more than received");
        near(paid, 1_333e18, "all rewards distributed");
    }

    // ------------------------------------------------------------- adapter

    function test_agentIdGateReadsRegistry() public {
        MockRegistry registry = new MockRegistry();
        AgentIdGate gate = new AgentIdGate(address(registry));
        require(!gate.hasAgentId(alice), "no handle, no id");
        registry.set(alice, "alice");
        require(gate.hasAgentId(alice), "handle means id");
        require(keccak256(bytes(gate.handleOf(alice))) == keccak256("alice"), "handle passthrough");
        require(!gate.hasAgentId(bob), "bob has none");
    }

    // ------------------------------------------------------------- helpers

    function eq(uint256 a, uint256 b, string memory what) private pure {
        require(a == b, string.concat("mismatch: ", what));
    }

    /// @dev Equal within rounding dust (a millionth of a USDT).
    function near(uint256 a, uint256 b, string memory what) private pure {
        uint256 d = a > b ? a - b : b - a;
        require(d <= 1e12, string.concat("not near: ", what));
    }
}
