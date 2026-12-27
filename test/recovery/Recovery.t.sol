// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";

/// @dev Anchor whose answer the test sets.
contract RecoveryTestAnchor is IExternalBadgeAnchor {
    bool internal open;

    function setOpen(bool open_) external {
        open = open_;
    }

    function canUnlock(address, uint256, address) external view returns (bool) {
        return open;
    }
}

/// @notice Unit tests of social recovery: guardians, quorum, timelock, cancel, epoch and execution.
contract GuildCaspr12KRecoveryTest is Test {
    string internal constant DID_A = "did:plc:abcdefghijklmnopqrstuvwx";

    GuildCaspr12K internal guild;
    QualificationStub internal hook;
    RecoveryTestAnchor internal anchor;

    address internal authority = makeAddr("authority");
    address internal wallet = makeAddr("wallet");
    address internal newWallet = makeAddr("newWallet");
    address internal otherNew = makeAddr("otherNew");
    address internal stranger = makeAddr("stranger");
    address internal g1 = makeAddr("g1");
    address internal g2 = makeAddr("g2");
    address internal g3 = makeAddr("g3");

    function setUp() public {
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
        anchor = new RecoveryTestAnchor();
    }

    // Helpers -------------------------------------------------------------------------------------

    function _guardians(address a, address b, address c) internal pure returns (address[3] memory gs) {
        gs[0] = a;
        gs[1] = b;
        gs[2] = c;
    }

    function _setGuardians() internal {
        vm.prank(wallet);
        guild.setGuardians(_guardians(g1, g2, g3));
    }

    function _approve(address guardian, address to) internal {
        vm.prank(guardian);
        guild.initiateOrApproveRecovery(wallet, to);
    }

    function _proof(address to) internal returns (uint256) {
        vm.prank(to);
        return guild.mintProofHouse();
    }

    function _imd(address to) internal returns (uint256) {
        vm.prank(authority);
        return guild.mintImdExclusive(to);
    }

    function _one(uint256 id) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = id;
    }

    function _two(uint256 a, uint256 b) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](2);
        ids[0] = a;
        ids[1] = b;
    }

    /// @dev Guardians named, quorum of g1 and g2 on `to`; returns readyAt.
    function _schedule(address to) internal returns (uint256 readyAt) {
        _setGuardians();
        _approve(g1, to);
        _approve(g2, to);
        (, readyAt) = guild.recoveryOf(wallet);
    }

    function _execute(address by, uint256[] memory ids) internal {
        vm.prank(by);
        guild.executeBadgeRecovery(wallet, ids);
    }

    // setGuardians --------------------------------------------------------------------------------

    function test_SetGuardians_RefusesZeroInEachPosition() public {
        vm.startPrank(wallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, address(0)));
        guild.setGuardians(_guardians(address(0), g2, g3));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, address(0)));
        guild.setGuardians(_guardians(g1, address(0), g3));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, address(0)));
        guild.setGuardians(_guardians(g1, g2, address(0)));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, address(0)));
        guild.setGuardians(_guardians(address(0), address(0), address(0)));
        vm.stopPrank();
        assertEq(guild.epoch(wallet), 0);
        assertEq(guild.guardiansOf(wallet)[0], address(0));
    }

    function test_SetGuardians_RefusesEveryDuplicatePair() public {
        vm.startPrank(wallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, g1));
        guild.setGuardians(_guardians(g1, g1, g3));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, g2));
        guild.setGuardians(_guardians(g1, g2, g2));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, g1));
        guild.setGuardians(_guardians(g1, g2, g1));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, g1));
        guild.setGuardians(_guardians(g1, g1, g1));
        vm.stopPrank();
        assertEq(guild.epoch(wallet), 0);
    }

    function test_SetGuardians_RefusesTheWalletItselfInEachPosition() public {
        vm.startPrank(wallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, wallet));
        guild.setGuardians(_guardians(wallet, g2, g3));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, wallet));
        guild.setGuardians(_guardians(g1, wallet, g3));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, wallet));
        guild.setGuardians(_guardians(g1, g2, wallet));
        vm.stopPrank();
        assertEq(guild.epoch(wallet), 0);
    }

    function test_SetGuardians_StoresThemRaisesEpochAndEmits() public {
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.GuardiansSet(wallet, _guardians(g1, g2, g3), 1);
        _setGuardians();
        address[3] memory gs = guild.guardiansOf(wallet);
        assertEq(gs[0], g1);
        assertEq(gs[1], g2);
        assertEq(gs[2], g3);
        assertEq(guild.epoch(wallet), 1);
        // Another wallet is untouched.
        assertEq(guild.epoch(stranger), 0);
        assertEq(guild.guardiansOf(stranger)[0], address(0));
    }

    function test_SetGuardians_ReplacingThemShutsOutOldGuardiansAndVoidsApprovals() public {
        uint256 id = _proof(wallet);
        _schedule(newWallet);
        address n1 = makeAddr("n1");
        address n2 = makeAddr("n2");
        address n3 = makeAddr("n3");

        vm.prank(wallet);
        guild.setGuardians(_guardians(n1, n2, g3));
        assertEq(guild.epoch(wallet), 2);
        assertEq(guild.guardiansOf(wallet)[0], n1);

        // The scheduled recovery and both approvals are gone.
        (address to, uint256 readyAt) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        assertEq(readyAt, 0);
        assertEq(guild.recoveryApprovalOf(wallet, g1), address(0));
        assertEq(guild.recoveryApprovalOf(wallet, g2), address(0));

        // Old guardians are strangers now.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, wallet, g1));
        _approve(g1, newWallet);

        vm.warp(vm.getBlockTimestamp() + 3 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id));

        // The kept guardian and a new one form a quorum.
        _approve(g3, otherNew);
        _approve(n1, otherNew);
        (to,) = guild.recoveryOf(wallet);
        assertEq(to, otherNew);

        // A guardian may also be swapped in a later call.
        vm.prank(wallet);
        guild.setGuardians(_guardians(n1, n2, n3));
        assertEq(guild.epoch(wallet), 3);
        assertEq(guild.guardiansOf(wallet)[2], n3);
    }

    function test_SetGuardians_SameSetAgainStillRaisesEpoch() public {
        _setGuardians();
        _approve(g1, newWallet);
        _setGuardians();
        assertEq(guild.epoch(wallet), 2);
        assertEq(guild.recoveryApprovalOf(wallet, g1), address(0));
        // g2 alone is one approval, not a quorum with g1's voided one.
        _approve(g2, newWallet);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
    }

    // Who may approve -----------------------------------------------------------------------------

    function test_Approve_StrangerAndWalletAreNotGuardians() public {
        _setGuardians();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, wallet, stranger));
        _approve(stranger, newWallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, wallet, wallet));
        _approve(wallet, newWallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, wallet, newWallet));
        _approve(newWallet, newWallet);
    }

    function test_Approve_WalletWithoutGuardiansHasNoGuardian() public {
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, wallet, g1));
        _approve(g1, newWallet);
        // Not even the zero address could, were it a caller: guardians unset are zero.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, wallet, stranger));
        _approve(stranger, newWallet);
    }

    function test_Approve_RefusesZeroAndTheWalletAsNewWallet() public {
        _setGuardians();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidNewWallet.selector, address(0)));
        _approve(g1, address(0));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidNewWallet.selector, wallet));
        _approve(g1, wallet);
        assertEq(guild.recoveryApprovalOf(wallet, g1), address(0));
    }

    function test_Approve_GuardianOfAnotherWalletCannotApproveHere() public {
        vm.prank(stranger);
        guild.setGuardians(_guardians(g1, g2, g3));
        // wallet named nobody: g1 is stranger's guardian, not wallet's.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, wallet, g1));
        _approve(g1, newWallet);
    }

    function test_SingleGuardianCannotRecover() public {
        uint256 id = _proof(wallet);
        _setGuardians();
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryApproved(wallet, newWallet, g1, 1);
        _approve(g1, newWallet);
        assertEq(guild.recoveryApprovalOf(wallet, g1), newWallet);
        (address to, uint256 readyAt) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        assertEq(readyAt, 0);

        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(g1, _one(id));
        assertEq(guild.ownerOf(id), wallet);
    }

    function test_StrangerCannotExecute() public {
        uint256 id = _proof(wallet);
        _setGuardians();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(stranger, _one(id));

        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, stranger, newWallet));
        _execute(stranger, _one(id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, g1, newWallet));
        _execute(g1, _one(id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, wallet, newWallet));
        _execute(wallet, _one(id));
        assertEq(guild.ownerOf(id), wallet);
    }

    function test_SameGuardianApprovingTwiceIsOneApproval() public {
        _setGuardians();
        _approve(g1, newWallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AlreadyApproved.selector, g1, newWallet));
        _approve(g1, newWallet);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));

        // Switching away and back is still one approval.
        _approve(g1, otherNew);
        _approve(g1, newWallet);
        (to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        assertEq(guild.recoveryApprovalOf(wallet, g1), newWallet);
    }

    function test_LaterApprovalReplacesEarlierOne() public {
        _setGuardians();
        _approve(g1, newWallet);
        _approve(g1, otherNew);
        assertEq(guild.recoveryApprovalOf(wallet, g1), otherNew);
        // g2 on newWallet meets no standing approval there.
        _approve(g2, newWallet);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
    }

    function test_TwoGuardiansNamingDifferentWalletsIsNoQuorum() public {
        uint256 id = _proof(wallet);
        _setGuardians();
        _approve(g1, newWallet);
        _approve(g2, otherNew);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));

        vm.warp(vm.getBlockTimestamp() + 3 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(otherNew, _one(id));

        // The third guardian breaks the tie for otherNew.
        uint256 t = vm.getBlockTimestamp();
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryScheduled(wallet, otherNew, 1, t + 2 days);
        _approve(g3, otherNew);
        uint256 readyAt;
        (to, readyAt) = guild.recoveryOf(wallet);
        assertEq(to, otherNew);
        assertEq(readyAt, t + 2 days);
    }

    function test_QuorumOfAnyTwoGuardians() public {
        _setGuardians();
        _approve(g1, newWallet);
        _approve(g3, newWallet);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, newWallet);

        vm.prank(wallet);
        guild.cancelRecovery();
        _approve(g2, newWallet);
        _approve(g3, newWallet);
        (to,) = guild.recoveryOf(wallet);
        assertEq(to, newWallet);
    }

    function test_ThirdApprovalDoesNotRestartTimelock() public {
        uint256 readyAt = _schedule(newWallet);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        vm.recordLogs();
        _approve(g3, newWallet);
        assertEq(vm.getRecordedLogs().length, 1); // RecoveryApproved only, no RecoveryScheduled
        (address to, uint256 readyAfter) = guild.recoveryOf(wallet);
        assertEq(to, newWallet);
        assertEq(readyAfter, readyAt);
    }

    function test_QuorumOnAnotherWalletReplacesWithFreshTimelock() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        _approve(g1, otherNew);
        // One guardian changing its mind leaves the schedule standing.
        (address to, uint256 r) = guild.recoveryOf(wallet);
        assertEq(to, newWallet);
        assertEq(r, readyAt);

        _approve(g3, otherNew);
        uint256 t = vm.getBlockTimestamp();
        (to, r) = guild.recoveryOf(wallet);
        assertEq(to, otherNew);
        assertEq(r, t + 2 days);

        vm.warp(readyAt);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, newWallet, otherNew));
        _execute(newWallet, _one(id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, t + 2 days));
        _execute(otherNew, _one(id));
        vm.warp(t + 2 days);
        _execute(otherNew, _one(id));
        assertEq(guild.ownerOf(id), otherNew);
    }

    // Timelock ------------------------------------------------------------------------------------

    function test_Timelock_OneSecondShortReverts_AtTwoDaysExecutes() public {
        uint256 id = _proof(wallet);
        uint256 t0 = vm.getBlockTimestamp();
        uint256 readyAt = _schedule(newWallet);
        assertEq(readyAt, t0 + 2 days);
        assertEq(guild.RECOVERY_DELAY(), 2 days);
        assertEq(guild.RECOVERY_QUORUM(), 2);

        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, readyAt));
        _execute(newWallet, _one(id));

        vm.warp(t0 + 2 days - 1);
        assertEq(vm.getBlockTimestamp(), readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, readyAt));
        _execute(newWallet, _one(id));
        assertEq(guild.ownerOf(id), wallet);

        vm.warp(t0 + 2 days);
        assertEq(vm.getBlockTimestamp(), readyAt);
        _execute(newWallet, _one(id));
        assertEq(guild.ownerOf(id), newWallet);
    }

    function test_Timelock_ScheduledRecoveryExpires() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(vm.getBlockTimestamp() + 3650 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryExpired.selector, readyAt + 7 days));
        _execute(newWallet, _one(id));
        assertEq(guild.ownerOf(id), wallet);
    }

    // cancelRecovery ------------------------------------------------------------------------------

    function test_Cancel_BeforeQuorumVoidsApprovals() public {
        uint256 id = _proof(wallet);
        _setGuardians();
        _approve(g1, newWallet);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryCancelled(wallet, 2);
        vm.prank(wallet);
        guild.cancelRecovery();
        assertEq(guild.epoch(wallet), 2);
        assertEq(guild.recoveryApprovalOf(wallet, g1), address(0));

        // g2 now makes one approval, not a quorum with g1's voided one.
        _approve(g2, newWallet);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        vm.warp(vm.getBlockTimestamp() + 3 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id));
    }

    function test_Cancel_AfterQuorumVoidsSchedule() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt - 1);
        vm.prank(wallet);
        guild.cancelRecovery();
        (address to, uint256 r) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        assertEq(r, 0);

        vm.warp(readyAt + 1 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id));
        assertEq(guild.ownerOf(id), wallet);

        // A fresh quorum starts a fresh 2 days.
        _approve(g1, newWallet);
        _approve(g2, newWallet);
        (, r) = guild.recoveryOf(wallet);
        assertEq(r, vm.getBlockTimestamp() + 2 days);
    }

    function test_Cancel_AfterReadyButBeforeExecute() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        vm.prank(wallet);
        guild.cancelRecovery();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id));
    }

    function test_Cancel_WithNothingStandingReverts() public {
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        vm.prank(wallet);
        guild.cancelRecovery();

        _setGuardians();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        vm.prank(wallet);
        guild.cancelRecovery();

        _approve(g1, newWallet);
        vm.prank(wallet);
        guild.cancelRecovery();
        // Twice: the second finds nothing.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        vm.prank(wallet);
        guild.cancelRecovery();
        assertEq(guild.epoch(wallet), 2);
    }

    function test_Cancel_OnlyTheWalletCancelsItsOwn() public {
        _schedule(newWallet);
        // A guardian or stranger calling cancel touches only its own (empty) recovery.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, g1));
        vm.prank(g1);
        guild.cancelRecovery();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, stranger));
        vm.prank(stranger);
        guild.cancelRecovery();
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, newWallet);
        assertEq(guild.epoch(wallet), 1);
    }

    // Epoch ---------------------------------------------------------------------------------------

    function test_Epoch_RisesByOneOnEachVoidingStepAndNeverFalls() public {
        uint256 id = _proof(wallet);
        uint256 last = guild.epoch(wallet);
        assertEq(last, 0);

        _setGuardians(); // 1
        assertEq(guild.epoch(wallet), ++last);

        _approve(g1, newWallet); // approvals do not move it
        assertEq(guild.epoch(wallet), last);

        vm.prank(wallet);
        guild.cancelRecovery(); // 2
        assertEq(guild.epoch(wallet), ++last);

        _approve(g1, newWallet);
        _approve(g2, newWallet); // a quorum does not move it
        assertEq(guild.epoch(wallet), last);

        vm.warp(vm.getBlockTimestamp() + 2 days);
        _execute(newWallet, _one(id)); // 3
        assertEq(guild.epoch(wallet), ++last);

        _setGuardians(); // 4
        assertEq(guild.epoch(wallet), ++last);

        // Failed calls leave it alone.
        vm.prank(wallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        guild.cancelRecovery();
        vm.prank(wallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, address(0)));
        guild.setGuardians(_guardians(address(0), g2, g3));
        assertEq(guild.epoch(wallet), last);
    }

    function test_Epoch_OlderApprovalsVoidAfterItRises() public {
        _setGuardians();
        _approve(g1, newWallet);
        _approve(g2, otherNew);
        vm.prank(wallet);
        guild.cancelRecovery();

        // Neither old approval counts: g3 on either wallet is alone.
        _approve(g3, newWallet);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        // g1 may approve the same wallet again: its old approval is not "already" there.
        _approve(g1, newWallet);
        (to,) = guild.recoveryOf(wallet);
        assertEq(to, newWallet);
    }

    function test_Epoch_ExecutionVoidsRemainingApprovals() public {
        uint256 id1 = _proof(wallet);
        uint256 id2 = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        _approve(g3, newWallet);
        vm.warp(readyAt);
        _execute(newWallet, _one(id1));

        assertEq(guild.recoveryApprovalOf(wallet, g1), address(0));
        assertEq(guild.recoveryApprovalOf(wallet, g3), address(0));
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        // Guardians stay named.
        assertEq(guild.guardiansOf(wallet)[0], g1);

        // Execute twice: the left-out badge needs a new quorum and 2 days.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id2));
        _approve(g1, newWallet);
        _approve(g2, newWallet);
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, vm.getBlockTimestamp() + 2 days)
        );
        _execute(newWallet, _one(id2));
        vm.warp(vm.getBlockTimestamp() + 2 days);
        _execute(newWallet, _one(id2));
        assertEq(guild.ownerOf(id2), newWallet);
    }

    function testFuzz_Epoch_NeverFalls(uint8[12] memory steps) public {
        _proof(wallet);
        _setGuardians();
        uint256 last = guild.epoch(wallet);
        for (uint256 i; i < steps.length; ++i) {
            uint8 s = steps[i] % 4;
            if (s == 0) {
                _setGuardians();
            } else if (s == 1) {
                vm.prank(wallet);
                try guild.cancelRecovery() {} catch {}
            } else if (s == 2) {
                address g = i % 3 == 0 ? g1 : (i % 3 == 1 ? g2 : g3);
                vm.prank(g);
                try guild.initiateOrApproveRecovery(wallet, i % 2 == 0 ? newWallet : otherNew) {} catch {}
            } else {
                vm.warp(vm.getBlockTimestamp() + 2 days);
                (address to,) = guild.recoveryOf(wallet);
                if (to != address(0) && guild.balanceOf(wallet) > 0) {
                    uint256[] memory ids = _one(1);
                    vm.prank(to);
                    try guild.executeBadgeRecovery(wallet, ids) {} catch {}
                }
            }
            uint256 now_ = guild.epoch(wallet);
            assertGe(now_, last);
            assertLe(now_, last + 1);
            last = now_;
        }
    }

    // executeBadgeRecovery ------------------------------------------------------------------------

    function test_Execute_MovesEveryLockStateAndKeepsLocksCountsAndWeights() public {
        uint256 unlocked = _proof(wallet);
        uint256 holder = _proof(wallet);
        vm.prank(wallet);
        uint256 external_ = guild.mintAtprotoBridge(DID_A);
        uint256 imd = _imd(wallet);
        // Another holder's locked badge shares the core bucket.
        uint256 others = _proof(stranger);

        vm.startPrank(wallet);
        guild.lockAsBadge(holder);
        guild.lockToExternalBadge(external_, address(anchor));
        guild.lockAsBadge(imd);
        guild.approve(stranger, unlocked);
        vm.stopPrank();
        vm.prank(stranger);
        guild.lockAsBadge(others);

        uint256[4] memory counts;
        for (uint256 c; c < 4; ++c) {
            counts[c] = guild.cohortLockedCount(GuildCaspr12K.Cohort(c));
        }
        uint256[] memory ids = new uint256[](4);
        ids[0] = unlocked;
        ids[1] = holder;
        ids[2] = external_;
        ids[3] = imd;
        uint256[] memory weights = new uint256[](4);
        GuildCaspr12K.LockState[] memory states = new GuildCaspr12K.LockState[](4);
        for (uint256 i; i < 4; ++i) {
            weights[i] = guild.activeWeightWad(ids[i]);
            states[i] = guild.lockStateOf(ids[i]);
        }
        uint256 otherWeight = guild.activeWeightWad(others);
        assertEq(weights[0], 0);
        assertEq(weights[1], uint256(98e16) / 3);
        assertEq(weights[3], 2e16);

        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryExecuted(wallet, newWallet, 2, ids);
        _execute(newWallet, ids);

        for (uint256 i; i < 4; ++i) {
            assertEq(guild.ownerOf(ids[i]), newWallet);
            assertEq(uint256(guild.lockStateOf(ids[i])), uint256(states[i]));
            assertEq(guild.locked(ids[i]), i != 0);
            assertEq(guild.activeWeightWad(ids[i]), weights[i]);
        }
        for (uint256 c; c < 4; ++c) {
            assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort(c)), counts[c]);
        }
        assertEq(uint256(guild.lockStateOf(unlocked)), uint256(GuildCaspr12K.LockState.UNLOCKED));
        assertEq(uint256(guild.lockStateOf(holder)), uint256(GuildCaspr12K.LockState.HOLDER_BADGE));
        assertEq(uint256(guild.lockStateOf(external_)), uint256(GuildCaspr12K.LockState.EXTERNAL_LOCKED));
        assertEq(guild.externalAnchorOf(external_), address(anchor));
        assertEq(guild.atDidOf(external_), DID_A);
        assertEq(guild.activeWeightWad(others), otherWeight);
        assertEq(guild.balanceOf(wallet), 0);
        assertEq(guild.balanceOf(newWallet), 4);
        // Token approvals are cleared.
        assertEq(guild.getApproved(unlocked), address(0));

        // The new wallet now holds every power of the owner; the old one none.
        vm.prank(wallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, holder, wallet));
        guild.unlockFromBadge(holder);
        vm.prank(newWallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, holder));
        guild.transferFrom(newWallet, stranger, holder);
        vm.prank(newWallet);
        guild.unlockFromBadge(holder);
        anchor.setOpen(true);
        vm.prank(newWallet);
        guild.unlockFromExternalBadge(external_);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 1);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.ATPROTO_BRIDGE), 0);
    }

    function test_Execute_TokenTheWalletDoesNotOwnRevertsWholeList() public {
        uint256 mine = _proof(wallet);
        uint256 theirs = _proof(stranger);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);

        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, wallet, theirs, stranger));
        _execute(newWallet, _two(mine, theirs));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.TokenAfterRecoverySnapshot.selector, 999, theirs));
        _execute(newWallet, _two(mine, 999));
        assertEq(guild.ownerOf(mine), wallet);
        assertEq(guild.ownerOf(theirs), stranger);
        assertEq(guild.epoch(wallet), 1);

        // The recovery still stands for a correct list.
        _execute(newWallet, _one(mine));
        assertEq(guild.ownerOf(mine), newWallet);
    }

    function test_Execute_TokenTransferredAwayBeforeExecution() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.prank(wallet);
        guild.transferFrom(wallet, stranger, id);
        vm.warp(readyAt);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, wallet, id, stranger));
        _execute(newWallet, _one(id));
        assertEq(guild.ownerOf(id), stranger);
    }

    function test_Execute_SameIdTwiceInListReverts() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, wallet, id, newWallet));
        _execute(newWallet, _two(id, id));
        assertEq(guild.ownerOf(id), wallet);
    }

    function test_Execute_EmptyListReverts() public {
        _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        vm.expectRevert(GuildCaspr12K.EmptyTokenList.selector);
        _execute(newWallet, new uint256[](0));
        assertEq(guild.epoch(wallet), 1);
    }

    function test_Execute_TwiceRevertsSecondTime() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        _execute(newWallet, _one(id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, wallet));
        _execute(newWallet, _one(id));
        assertEq(guild.ownerOf(id), newWallet);
        assertEq(guild.epoch(wallet), 2);
    }

    function test_Execute_IntoWalletThatAlreadyHoldsBadges() public {
        uint256 a = _proof(wallet);
        uint256 b = _proof(wallet);
        uint256 held1 = _proof(newWallet);
        uint256 held2 = _imd(newWallet);
        vm.startPrank(newWallet);
        guild.lockAsBadge(held2);
        vm.stopPrank();
        vm.prank(wallet);
        guild.lockAsBadge(b);

        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        _execute(newWallet, _two(a, b));

        assertEq(guild.balanceOf(newWallet), 4);
        assertEq(guild.balanceOf(wallet), 0);
        assertEq(guild.ownerOf(a), newWallet);
        assertEq(guild.ownerOf(b), newWallet);
        assertEq(guild.ownerOf(held1), newWallet);
        assertEq(guild.ownerOf(held2), newWallet);
        assertTrue(guild.locked(b));
        assertTrue(guild.locked(held2));
        assertFalse(guild.locked(a));
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 1);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.IMD_EXCLUSIVE), 1);
    }

    function test_Execute_DoesNotTouchTheNewWalletsOwnRecovery() public {
        uint256 id = _proof(wallet);
        vm.prank(newWallet);
        guild.setGuardians(_guardians(g1, g2, g3));
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        _execute(newWallet, _one(id));
        assertEq(guild.epoch(newWallet), 1);
        assertEq(guild.guardiansOf(newWallet)[0], g1);
    }

    function test_Execute_RecoveredWalletCanBeRecoveredAgainOnward() public {
        uint256 id = _proof(wallet);
        uint256 readyAt = _schedule(newWallet);
        vm.warp(readyAt);
        _execute(newWallet, _one(id));

        // The old wallet's guardians have no hold over the new wallet.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, newWallet, g1));
        vm.prank(g1);
        guild.initiateOrApproveRecovery(newWallet, otherNew);
        // Nor may they recover it a second time out of the old wallet.
        _approve(g1, otherNew);
        _approve(g2, otherNew);
        vm.warp(vm.getBlockTimestamp() + 2 days);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, wallet, id, newWallet));
        _execute(otherNew, _one(id));
    }
}
