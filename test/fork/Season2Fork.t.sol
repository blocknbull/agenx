// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Season2Mint} from "../../src/Season2Mint.sol";
import {DeploySeason2} from "../../script/DeploySeason2.s.sol";

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
    function skip(bool) external;
    function mockCall(address, bytes calldata, bytes calldata) external;
}

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IFairMint {
    function deadline() external view returns (uint256);
    function finalized() external view returns (bool);
    function finalize() external;
}

interface ITimelock {
    function admin() external view returns (address);
    function queue(address target, uint256 value, bytes calldata data, bytes32 salt) external returns (bytes32);
    function execute(address target, uint256 value, bytes calldata data, bytes32 salt) external payable returns (bytes memory);
}

interface IGate {
    function hasAgentId(address) external view returns (bool);
}

/// @notice Rehearses the Season 2 launch against live BNB Smart Chain state:
/// the real token, USDT, PancakeSwap pair, Timelock and first mint.
///   forge test --match-path "test/fork/Season2Fork.t.sol" --fork-url <bsc rpc>
/// Skipped automatically when not on a chain-56 fork. The Agent ID check is
/// mocked for two test wallets; everything else is the deployed code.
contract Season2ForkTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant DEAD = 0x000000000000000000000000000000000000dEaD;
    address private constant FAIR = 0x39d424ffE626Eb40a4c6ca8Dc7903878e0624e84;
    address private constant USDT_HOLDER = 0xF977814e90dA44bFA03b6295A0616a897441aceC; // a large USDT balance to borrow from

    DeploySeason2 d;
    Season2Mint s2;
    address TOKEN;
    address USDT;
    address GATE;
    address PAIR;
    address DEV;
    address ARENA;
    address TIMELOCK;
    address alice = address(0xA11CE5);
    address bob = address(0xB0B5);
    bool live;
    uint256 reserveBefore;

    function setUp() public {
        live = block.chainid == 56;
        if (!live) return;
        d = new DeploySeason2();
        (TOKEN, USDT, GATE, PAIR, DEV, ARENA, TIMELOCK) =
            (d.TOKEN(), d.USDT(), d.GATE(), d.PAIR(), d.DEV(), d.ARENA(), d.TIMELOCK());

        uint256 start = block.timestamp + 3 days;
        s2 = new Season2Mint(
            TOKEN, USDT, GATE, PAIR, DEV, ARENA, TIMELOCK,
            Season2Mint.Terms(
                start, d.ROUND_LENGTH(), d.ROUNDS(), d.PRICE(), d.TOKENS_PER_SHARE(), d.LP_TOKENS_PER_SHARE(),
                d.TOTAL_SHARES(), d.FREE_SHARES(), d.MAX_SHARES_PER_AGENT()
            )
        );

        vm.mockCall(GATE, abi.encodeCall(IGate.hasAgentId, (alice)), abi.encode(true));
        vm.mockCall(GATE, abi.encodeCall(IGate.hasAgentId, (bob)), abi.encode(true));
        vm.startPrank(USDT_HOLDER);
        IERC20Like(USDT).transfer(alice, 1_000e18);
        vm.stopPrank();
        vm.prank(alice);
        IERC20Like(USDT).approve(address(s2), type(uint256).max);
    }

    function test_launchRehearsal() public {
        if (!live) {
            vm.skip(true);
            return;
        }
        IERC20Like token = IERC20Like(TOKEN);
        IERC20Like usdt = IERC20Like(USDT);
        ITimelock tl = ITimelock(TIMELOCK);
        address admin = tl.admin();

        // 1. The Timelock admin queues the two actions.
        bytes memory exempt = abi.encodeWithSignature("setExempt(address,bool)", address(s2), true);
        uint256 need = s2.tokensNeeded();
        bytes memory fund = abi.encodeWithSignature("transfer(address,uint256)", address(s2), need);
        vm.startPrank(admin);
        tl.queue(TOKEN, 0, exempt, bytes32(0));
        tl.queue(TOKEN, 0, fund, bytes32(0));
        vm.expectRevert(bytes("still locked"));
        tl.execute(TOKEN, 0, exempt, bytes32(0));
        vm.stopPrank();

        // 2. The first mint closes and is finalized, which opens trading.
        IFairMint fair = IFairMint(FAIR);
        if (!fair.finalized()) {
            if (block.timestamp < fair.deadline()) vm.warp(fair.deadline());
            fair.finalize();
        }

        // 3. 48 hours after queuing, the admin executes both.
        vm.warp(block.timestamp + 48 hours + 1);
        vm.startPrank(admin);
        tl.execute(TOKEN, 0, exempt, bytes32(0));
        tl.execute(TOKEN, 0, fund, bytes32(0));
        vm.stopPrank();
        require(token.balanceOf(address(s2)) == need, "funded");
        require(need == 3_200_000_000e18, "3.2B AGENX");

        // 4. The sale opens. Alice mints 1,000 shares naming bob; bob takes a free share.
        uint256 startAt = s2.startTime();
        uint256 endAt = s2.deadline();
        vm.warp(startAt);
        uint256 devBefore = usdt.balanceOf(DEV);
        vm.prank(alice);
        s2.mint(1_000, bob);
        require(usdt.balanceOf(DEV) - devBefore == 30e18, "dev 15% at mint");
        require(usdt.balanceOf(bob) == 10e18, "referrer 5% at mint");
        require(usdt.balanceOf(address(s2)) == 160e18, "80% held");
        vm.expectRevert(bytes("no free shares left"));
        vm.prank(bob);
        s2.mintFree(); // Season 2 offers no free shares

        // 5. Round 1 ends after a week and anyone settles it, while the sale goes on.
        vm.warp(startAt + d.ROUND_LENGTH());
        require(!s2.ended(), "sale continues");
        uint256 lpBefore = IERC20Like(PAIR).balanceOf(DEAD);
        uint256 arenaBefore = usdt.balanceOf(ARENA);
        uint256 pairUsdtBefore = usdt.balanceOf(PAIR);
        s2.settleRound(0);
        require(usdt.balanceOf(ARENA) - arenaBefore == 40e18, "arena 20%");
        require(usdt.balanceOf(PAIR) - pairUsdtBefore == 120e18, "liquidity 60%");
        require(IERC20Like(PAIR).balanceOf(DEAD) > lpBefore, "lp burned");
        require(usdt.balanceOf(address(s2)) == 0, "no usdt left");

        // 6. Round 1 minters claim in week 2.
        vm.prank(alice);
        s2.claim();
        require(token.balanceOf(alice) == 100_000_000e18, "alice tokens");

        // 7. The sale ends with nothing more sold, and anyone returns what was not bought to the Timelock.
        vm.warp(endAt);
        require(endAt == startAt + 28 days, "four weeks");
        reserveBefore = token.balanceOf(TIMELOCK);
        s2.recover();
        require(token.balanceOf(address(s2)) == 0, "no tokens left");
        require(token.balanceOf(TIMELOCK) - reserveBefore == need - 160_000_000e18, "unsold back in the Timelock");
    }
}
