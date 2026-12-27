// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {FuzzAnchor} from "./FuzzAnchor.sol";

/// @notice Fuzzes the execution moment of a scheduled recovery around its 2-day timelock, and checks
///         that execution reverts `RecoveryNotReady` strictly before `readyAt` and succeeds from
///         exactly `readyAt` onward, carrying the badge's lock state across untouched.
contract RecoveryFuzzTest is Test {
    GuildCaspr12K internal guild;
    QualificationStub internal hook;
    address internal authority = makeAddr("authority");
    address internal alice = makeAddr("alice");
    address internal newWallet = makeAddr("newWallet");
    address internal g1 = makeAddr("g1");
    address internal g2 = makeAddr("g2");
    address internal g3 = makeAddr("g3");

    function setUp() public {
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_RecoveryReadyBoundary(uint256 offsetSeed, bool lockBadge) public {
        vm.prank(alice);
        uint256 tokenId = guild.mintProofHouse();
        if (lockBadge) {
            vm.prank(alice);
            guild.lockAsBadge(tokenId);
        }

        vm.prank(alice);
        guild.setGuardians([g1, g2, g3]);
        vm.prank(g1);
        guild.initiateOrApproveRecovery(alice, newWallet);
        vm.prank(g2);
        guild.initiateOrApproveRecovery(alice, newWallet);

        (address scheduledNewWallet, uint256 readyAt) = guild.recoveryOf(alice);
        assertEq(scheduledNewWallet, newWallet);
        assertEq(readyAt, vm.getBlockTimestamp() + guild.RECOVERY_DELAY());

        // Land within one day either side of readyAt, never before genesis.
        int256 offset = int256(bound(offsetSeed, 0, 2 days)) - int256(1 days);
        uint256 target = offset >= 0 ? readyAt + uint256(offset) : readyAt - uint256(-offset);
        vm.warp(target);

        uint256[] memory ids = new uint256[](1);
        ids[0] = tokenId;

        if (vm.getBlockTimestamp() < readyAt) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, readyAt));
            vm.prank(newWallet);
            guild.executeBadgeRecovery(alice, ids);
            assertEq(guild.ownerOf(tokenId), alice);
        } else {
            vm.prank(newWallet);
            guild.executeBadgeRecovery(alice, ids);
            assertEq(guild.ownerOf(tokenId), newWallet);
            assertEq(guild.locked(tokenId), lockBadge);
        }
    }

    /// @dev A third approval on an already-scheduled new wallet must not push `readyAt` out, whatever
    ///      moment it lands at relative to the original schedule.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_ThirdApprovalNeverExtendsTimelock(uint256 delaySeed) public {
        vm.prank(alice);
        guild.setGuardians([g1, g2, g3]);
        vm.prank(g1);
        guild.initiateOrApproveRecovery(alice, newWallet);
        vm.prank(g2);
        guild.initiateOrApproveRecovery(alice, newWallet);
        (, uint256 readyAt) = guild.recoveryOf(alice);

        uint256 delay = bound(delaySeed, 0, 3 days);
        vm.warp(vm.getBlockTimestamp() + delay);

        vm.prank(g3);
        guild.initiateOrApproveRecovery(alice, newWallet);
        (address scheduledNewWallet, uint256 readyAtAfter) = guild.recoveryOf(alice);
        assertEq(scheduledNewWallet, newWallet);
        assertEq(readyAtAfter, readyAt);
    }

    /// @dev The quorum comes at a random time after the first approval, while that approval still
    ///      counts, and the execution within three seconds of the 2 days, for a badge in any lock
    ///      state. Only the new wallet can execute, once, and lock state, anchor, count and weight
    ///      come through unchanged.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_ExecutionToTheSecondKeepsLock(uint256 gap, uint256 offset, uint256 lockKind) public {
        address anchor = address(new FuzzAnchor());
        lockKind = bound(lockKind, 0, 2);
        vm.startPrank(alice);
        uint256 id = guild.mintProofHouse();
        if (lockKind == 1) guild.lockAsBadge(id);
        if (lockKind == 2) guild.lockToExternalBadge(id, anchor);
        guild.setGuardians([g1, g2, g3]);
        vm.stopPrank();

        vm.prank(g1);
        guild.initiateOrApproveRecovery(alice, newWallet);
        vm.warp(vm.getBlockTimestamp() + bound(gap, 0, guild.RECOVERY_WINDOW()));
        vm.prank(g3);
        guild.initiateOrApproveRecovery(alice, newWallet);
        uint256 readyAt = vm.getBlockTimestamp() + 2 days;

        vm.warp(readyAt - 3 + bound(offset, 0, 6));
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        uint256 weight = guild.activeWeightWad(id);

        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, g1, newWallet));
        vm.prank(g1);
        guild.executeBadgeRecovery(alice, ids);

        bool ready = vm.getBlockTimestamp() >= readyAt;
        if (!ready) vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, readyAt));
        vm.prank(newWallet);
        guild.executeBadgeRecovery(alice, ids);

        assertEq(guild.ownerOf(id), ready ? newWallet : alice);
        assertEq(guild.epoch(alice), ready ? 2 : 1);
        assertEq(uint8(guild.lockStateOf(id)), lockKind);
        assertEq(guild.externalAnchorOf(id), lockKind == 2 ? anchor : address(0));
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), lockKind == 0 ? 0 : 1);
        assertEq(guild.activeWeightWad(id), weight);

        if (ready) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
            vm.prank(newWallet);
            guild.executeBadgeRecovery(alice, ids);
        }
    }

    /// @dev The wallet cancels at any time after the quorum, before or after the 2 days. The recovery
    ///      is void for good, and a new quorum waits its own full 2 days.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_CancelVoidsAtAnyTime(uint256 cancelAfter, uint256 waitAfter) public {
        vm.startPrank(alice);
        uint256[] memory ids = new uint256[](1);
        ids[0] = guild.mintProofHouse();
        guild.setGuardians([g1, g2, g3]);
        vm.stopPrank();
        _approveBoth();

        vm.warp(vm.getBlockTimestamp() + bound(cancelAfter, 0, 4 days));
        vm.prank(alice);
        guild.cancelRecovery();
        assertEq(guild.epoch(alice), 2);

        vm.warp(vm.getBlockTimestamp() + bound(waitAfter, 0, 4 days));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        vm.prank(newWallet);
        guild.executeBadgeRecovery(alice, ids);

        _approveBoth();
        (, uint256 readyAt) = guild.recoveryOf(alice);
        assertEq(readyAt, vm.getBlockTimestamp() + 2 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, readyAt));
        vm.prank(newWallet);
        guild.executeBadgeRecovery(alice, ids);
        assertEq(guild.ownerOf(ids[0]), alice);
    }

    function _approveBoth() internal {
        vm.prank(g1);
        guild.initiateOrApproveRecovery(alice, newWallet);
        vm.prank(g2);
        guild.initiateOrApproveRecovery(alice, newWallet);
    }
}
