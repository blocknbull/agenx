// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Timelock} from "../src/Timelock.sol";
import {TeamVesting} from "../src/TeamVesting.sol";
import {ArenaToken} from "../src/ArenaToken.sol";
import {MockUSDT} from "./mocks/Mocks.sol";

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function expectRevert(bytes calldata) external;
}

contract GovernanceTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    Timelock timelock;
    ArenaToken token;
    address multisig = address(0x5AFE);
    address stranger = address(0xBAD);
    bytes32 constant SALT = bytes32(0);

    function setUp() public {
        timelock = new Timelock(multisig);
        token = new ArenaToken(address(this));
        token.transferOwnership(address(timelock));
        timelock.acceptOwnershipOf(address(token));
    }

    // -------------------------------------------------------------- timelock

    function test_timelockOwnsTokenAfterHandover() public view {
        require(token.owner() == address(timelock), "timelock is not the owner");
    }

    function test_actionRunsOnlyAfter48Hours() public {
        bytes memory data = abi.encodeCall(ArenaToken.setTaxBps, (100));
        vm.prank(multisig);
        timelock.queue(address(token), 0, data, SALT);

        vm.expectRevert(bytes("still locked"));
        vm.prank(multisig);
        timelock.execute(address(token), 0, data, SALT);

        vm.warp(block.timestamp + 48 hours - 1);
        vm.expectRevert(bytes("still locked"));
        vm.prank(multisig);
        timelock.execute(address(token), 0, data, SALT);

        vm.warp(block.timestamp + 1);
        vm.prank(multisig);
        timelock.execute(address(token), 0, data, SALT);
        require(token.taxBps() == 100, "action did not run");

        vm.expectRevert(bytes("not queued"));
        vm.prank(multisig);
        timelock.execute(address(token), 0, data, SALT);
    }

    function test_ownerActionsCannotSkipTheTimelock() public {
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", multisig));
        vm.prank(multisig);
        token.setTaxBps(0);
    }

    function test_onlyAdminQueuesExecutesAndCancels() public {
        bytes memory data = abi.encodeCall(ArenaToken.setTaxBps, (100));
        vm.expectRevert(bytes("not admin"));
        vm.prank(stranger);
        timelock.queue(address(token), 0, data, SALT);

        vm.prank(multisig);
        bytes32 id = timelock.queue(address(token), 0, data, SALT);
        vm.warp(block.timestamp + 48 hours);

        vm.expectRevert(bytes("not admin"));
        vm.prank(stranger);
        timelock.execute(address(token), 0, data, SALT);
        vm.expectRevert(bytes("not admin"));
        vm.prank(stranger);
        timelock.cancel(id);
    }

    function test_cancelledActionCannotRun() public {
        bytes memory data = abi.encodeCall(ArenaToken.setTaxBps, (100));
        vm.startPrank(multisig);
        bytes32 id = timelock.queue(address(token), 0, data, SALT);
        timelock.cancel(id);
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(bytes("not queued"));
        timelock.execute(address(token), 0, data, SALT);
        vm.stopPrank();
        require(token.taxBps() == 300, "tax changed");
    }

    function test_actionExpiresAfterGrace() public {
        bytes memory data = abi.encodeCall(ArenaToken.setTaxBps, (100));
        vm.startPrank(multisig);
        timelock.queue(address(token), 0, data, SALT);
        vm.warp(block.timestamp + 48 hours + 14 days + 1);
        vm.expectRevert(bytes("expired"));
        timelock.execute(address(token), 0, data, SALT);
        vm.stopPrank();
    }

    function test_sameActionNeedsADifferentSalt() public {
        bytes memory data = abi.encodeCall(ArenaToken.setTaxBps, (100));
        vm.startPrank(multisig);
        timelock.queue(address(token), 0, data, SALT);
        vm.expectRevert(bytes("already queued"));
        timelock.queue(address(token), 0, data, SALT);
        timelock.queue(address(token), 0, data, bytes32(uint256(1)));
        vm.stopPrank();
    }

    function test_targetRevertReasonBubblesUp() public {
        bytes memory data = abi.encodeCall(ArenaToken.setTaxBps, (301)); // above the 3% cap
        vm.startPrank(multisig);
        timelock.queue(address(token), 0, data, SALT);
        vm.warp(block.timestamp + 48 hours);
        vm.expectRevert(bytes("above cap"));
        timelock.execute(address(token), 0, data, SALT);
        vm.stopPrank();
    }

    function test_adminChangeIsItselfTimelocked() public {
        address newSafe = address(0x5AFE2);
        vm.expectRevert(bytes("only via timelock"));
        vm.prank(multisig);
        timelock.setPendingAdmin(newSafe);

        bytes memory data = abi.encodeCall(Timelock.setPendingAdmin, (newSafe));
        vm.startPrank(multisig);
        timelock.queue(address(timelock), 0, data, SALT);
        vm.warp(block.timestamp + 48 hours);
        timelock.execute(address(timelock), 0, data, SALT);
        vm.stopPrank();

        vm.expectRevert(bytes("not pending admin"));
        vm.prank(stranger);
        timelock.acceptAdmin();
        vm.prank(newSafe);
        timelock.acceptAdmin();
        require(timelock.admin() == newSafe, "admin not changed");
    }

    function test_acceptOwnershipOfCannotGrabUnofferedContracts() public {
        ArenaToken other = new ArenaToken(address(this));
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", address(timelock)));
        timelock.acceptOwnershipOf(address(other));
    }

    // --------------------------------------------------------------- vesting

    function test_vestingReleasesInAStraightLine() public {
        MockUSDT t = new MockUSDT();
        address team = address(0x7EA4);
        uint256 start = block.timestamp + 10 days;
        TeamVesting v = new TeamVesting(address(t), team, start, 365 days);
        t.mint(address(v), 70_000_000e18);

        vm.expectRevert(bytes("nothing vested"));
        v.release();
        vm.warp(start);
        vm.expectRevert(bytes("nothing vested"));
        v.release();

        vm.warp(start + 73 days); // one fifth
        require(v.releasable() == 14_000_000e18, "20% not vested");
        vm.prank(stranger); // anyone may trigger; tokens still go to the team
        v.release();
        require(t.balanceOf(team) == 14_000_000e18, "team not paid");
        require(t.balanceOf(stranger) == 0, "caller got tokens");
        require(v.releasable() == 0, "double release");

        vm.warp(start + 365 days / 2);
        v.release();
        require(t.balanceOf(team) == 35_000_000e18, "half not vested");

        vm.warp(start + 365 days + 1000 days);
        v.release();
        require(t.balanceOf(team) == 70_000_000e18, "not fully vested");
        require(t.balanceOf(address(v)) == 0, "tokens left behind");
    }

    function test_onlyBeneficiaryCanRedirect() public {
        MockUSDT t = new MockUSDT();
        address team = address(0x7EA4);
        TeamVesting v = new TeamVesting(address(t), team, block.timestamp, 365 days);
        vm.expectRevert(bytes("not beneficiary"));
        vm.prank(stranger);
        v.setBeneficiary(stranger);
        vm.prank(team);
        v.setBeneficiary(address(0x7EA5));
        require(v.beneficiary() == address(0x7EA5), "beneficiary not changed");
    }
}
