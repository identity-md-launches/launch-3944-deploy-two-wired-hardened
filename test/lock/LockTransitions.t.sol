// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {IERC4906} from "../../src/interfaces/IERC4906.sol";
import {IERC5192} from "../../src/interfaces/IERC5192.sol";
import {
    LockBase,
    LockSwitchAnchor,
    LockExactArgsAnchor,
    LockRevertingAnchor,
    LockSilentAnchor,
    LockReadingAnchor,
    LockReentrantAnchor
} from "./LockBase.sol";

/// @notice Every lock transition, every refused one, their events and cohortLockedCount at each step.
contract LockTransitionsTest is LockBase {
    using LockTransitionsLib for Vm.Log[];

    LockSwitchAnchor internal yes;
    LockSwitchAnchor internal no;

    function setUp() public override {
        super.setUp();
        yes = new LockSwitchAnchor(true);
        no = new LockSwitchAnchor(false);
    }

    // Default state ------------------------------------------------------------------------------

    function test_NewBadgeOfEveryCohortIsUnlocked() public {
        for (uint8 c; c < 4; ++c) {
            uint256 id = _mint(GuildCaspr12K.Cohort(c), alice);
            _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
            assertEq(guild.activeWeightWad(id), 0);
        }
        _assertCounts(0, 0, 0, 0);
    }

    function test_RevertWhen_LockViewsAskAnUnmintedId() public {
        _proof(alice);
        for (uint256 id; id < 3; id += 2) {
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
            guild.locked(id);
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
            guild.lockStateOf(id);
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
            guild.activeWeightWad(id);
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
            guild.externalAnchorOf(id);
        }
    }

    // HOLDER_BADGE -------------------------------------------------------------------------------

    function test_LockAsBadgeThenUnlockEveryCohort() public {
        for (uint8 c; c < 4; ++c) {
            GuildCaspr12K.Cohort cohort = GuildCaspr12K.Cohort(c);
            uint256 id = _mint(cohort, alice);

            vm.expectEmit(address(guild));
            emit IERC5192.Locked(id);
            vm.expectEmit(address(guild));
            emit IERC4906.MetadataUpdate(id);
            _lockBadge(alice, id);
            _assertState(id, GuildCaspr12K.LockState.HOLDER_BADGE, address(0));
            assertEq(_count(cohort), 1);

            vm.expectEmit(address(guild));
            emit IERC5192.Unlocked(id);
            vm.expectEmit(address(guild));
            emit IERC4906.MetadataUpdate(id);
            _unlockBadge(alice, id);
            _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
            assertEq(_count(cohort), 0);
        }
        _assertCounts(0, 0, 0, 0);
    }

    function test_LockAndUnlockEmitExactlyTwoLogs() public {
        uint256 id = _proof(alice);
        vm.recordLogs();
        _lockBadge(alice, id);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        logs.expectLog(0, address(guild), IERC5192.Locked.selector, id);
        logs.expectLog(1, address(guild), IERC4906.MetadataUpdate.selector, id);

        _unlockBadge(alice, id);
        logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        logs.expectLog(0, address(guild), IERC5192.Unlocked.selector, id);
        logs.expectLog(1, address(guild), IERC4906.MetadataUpdate.selector, id);
    }

    function test_UnlockFromBadgeIsFreeAtAnyTime() public {
        uint256 id = _proof(alice);
        vm.deal(alice, 0);
        _lockBadge(alice, id);
        // Same block.
        _unlockBadge(alice, id);
        _lockBadge(alice, id);
        vm.warp(vm.getBlockTimestamp() + 3650 days);
        vm.roll(block.number + 1_000_000);
        _unlockBadge(alice, id);
        assertEq(alice.balance, 0);
        assertEq(address(guild).balance, 0);
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
    }

    function test_LockUnlockCyclesKeepCountsExact() public {
        uint256 a = _imd(alice);
        uint256 b = _proof(alice);
        uint256 c = _leader(bob);
        uint256 d = _bridge(bob);
        for (uint256 i; i < 5; ++i) {
            _lockBadge(alice, a);
            _assertCounts(1, 0, 0, 0);
            _lockBadge(alice, b);
            _assertCounts(1, 1, 0, 0);
            _lockBadge(bob, c);
            _assertCounts(1, 1, 1, 0);
            _lockExternal(bob, d, address(yes));
            _assertCounts(1, 1, 1, 1);
            _unlockBadge(alice, a);
            _assertCounts(0, 1, 1, 1);
            vm.prank(bob);
            guild.unlockFromExternalBadge(d);
            _assertCounts(0, 1, 1, 0);
            _unlockBadge(bob, c);
            _assertCounts(0, 1, 0, 0);
            _unlockBadge(alice, b);
            _assertCounts(0, 0, 0, 0);
        }
    }

    function test_RevertWhen_LockAsBadgeTwice() public {
        uint256 id = _proof(alice);
        _lockBadge(alice, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        _lockBadge(alice, id);
        _assertState(id, GuildCaspr12K.LockState.HOLDER_BADGE, address(0));
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_UnlockFromBadgeTwice() public {
        uint256 id = _proof(alice);
        _lockBadge(alice, id);
        _unlockBadge(alice, id);
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, GuildCaspr12K.LockState.UNLOCKED)
        );
        _unlockBadge(alice, id);
        _assertCounts(0, 0, 0, 0);
    }

    function test_RevertWhen_UnlockFromBadgeNeverLocked() public {
        uint256 id = _imd(alice);
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, GuildCaspr12K.LockState.UNLOCKED)
        );
        _unlockBadge(alice, id);
        _assertCounts(0, 0, 0, 0);
    }

    function test_RevertWhen_StrangerLocksOrUnlocks() public {
        uint256 id = _proof(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, stranger));
        _lockBadge(stranger, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, stranger));
        _lockExternal(stranger, id, address(yes));
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));

        _lockBadge(alice, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, stranger));
        _unlockBadge(stranger, id);
        _assertState(id, GuildCaspr12K.LockState.HOLDER_BADGE, address(0));
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_AuthorityLocksOrUnlocksAnImdBadge() public {
        uint256 id = _imd(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, authority));
        _lockBadge(authority, id);
        _lockBadge(alice, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, authority));
        _unlockBadge(authority, id);
        _assertCounts(1, 0, 0, 0);
    }

    function test_RevertWhen_ApprovedOperatorLocksOrUnlocks() public {
        uint256 id = _proof(alice);
        vm.startPrank(alice);
        guild.approve(bob, id);
        guild.setApprovalForAll(carol, true);
        vm.stopPrank();
        for (uint256 i; i < 2; ++i) {
            address op = i == 0 ? bob : carol;
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, op));
            _lockBadge(op, id);
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, op));
            _lockExternal(op, id, address(yes));
        }
        _lockBadge(alice, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, bob));
        _unlockBadge(bob, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, carol));
        _unlockBadge(carol, id);
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_LockingAnUnmintedId() public {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        _lockBadge(alice, 1);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        _lockExternal(alice, 1, address(yes));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0));
        _unlockBadge(alice, 0);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0));
        vm.prank(alice);
        guild.unlockFromExternalBadge(0);
    }

    function test_FormerOwnerCannotUnlockAfterTheBadgeMoved() public {
        uint256 id = _proof(alice);
        vm.prank(alice);
        guild.transferFrom(alice, bob, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, alice));
        _lockBadge(alice, id);
        _lockBadge(bob, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, alice));
        _unlockBadge(alice, id);
        _unlockBadge(bob, id);
        _assertCounts(0, 0, 0, 0);
    }

    // EXTERNAL_LOCKED ----------------------------------------------------------------------------

    function test_LockToExternalBadgeThenUnlock() public {
        uint256 id = _bridge(alice);
        vm.recordLogs();
        _lockExternal(alice, id, address(yes));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 3);
        logs.expectLog(0, address(guild), IERC5192.Locked.selector, id);
        logs.expectLog(1, address(guild), IERC4906.MetadataUpdate.selector, id);
        assertEq(logs[2].topics.length, 3);
        assertEq(logs[2].topics[0], GuildCaspr12K.ExternalAnchorSet.selector);
        assertEq(uint256(logs[2].topics[1]), id);
        assertEq(address(uint160(uint256(logs[2].topics[2]))), address(yes));
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(yes));
        _assertCounts(0, 0, 0, 1);

        vm.recordLogs();
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        logs.expectLog(0, address(guild), IERC5192.Unlocked.selector, id);
        logs.expectLog(1, address(guild), IERC4906.MetadataUpdate.selector, id);
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
        _assertCounts(0, 0, 0, 0);
    }

    function test_AnchorIsAskedWithCollectionTokenAndCaller() public {
        LockExactArgsAnchor exact = new LockExactArgsAnchor();
        uint256 id = _proof(alice);
        uint256 other = _proof(alice);
        _lockExternal(alice, id, address(exact));

        exact.permit(address(guild), other, alice); // wrong token
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(exact)));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        exact.permit(address(this), id, alice); // wrong collection
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(exact)));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        exact.permit(address(guild), id, bob); // wrong caller
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(exact)));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        exact.permit(address(guild), id, alice);
        vm.expectCall(address(exact), abi.encodeCall(exact.canUnlock, (address(guild), id, alice)));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
    }

    function test_RevertWhen_ExternalUnlockWhileAnchorSaysNo() public {
        uint256 id = _leader(alice);
        _lockExternal(alice, id, address(no));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(no)));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(no));
        _assertCounts(0, 0, 1, 0);
        // The free unlock does not apply to an external lock.
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, GuildCaspr12K.LockState.EXTERNAL_LOCKED)
        );
        _unlockBadge(alice, id);
        _assertCounts(0, 0, 1, 0);
    }

    function test_AnchorThatChangesItsAnswer() public {
        LockSwitchAnchor sw = new LockSwitchAnchor(false);
        uint256 id = _proof(alice);
        _lockExternal(alice, id, address(sw));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(sw)));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        sw.setAnswer(true);
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertCounts(0, 0, 0, 0);

        // Locked again; the anchor turns from yes to no before the holder asks.
        _lockExternal(alice, id, address(sw));
        sw.setAnswer(false);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(sw)));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(sw));
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_AnchorReverts() public {
        LockRevertingAnchor bad = new LockRevertingAnchor();
        uint256 id = _proof(alice);
        _lockExternal(alice, id, address(bad));

        vm.expectRevert(abi.encodeWithSelector(LockRevertingAnchor.AnchorSaysNo.selector, id));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        bad.setMode(1);
        vm.expectRevert(bytes("anchor says no"));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        bad.setMode(2);
        vm.expectRevert(bytes(""));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(bad));
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_AnchorReturnsNoData() public {
        LockSilentAnchor silent = new LockSilentAnchor();
        uint256 id = _proof(alice);
        _lockExternal(alice, id, address(silent));
        vm.expectRevert();
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(silent));
        _assertCounts(0, 1, 0, 0);
    }

    function test_AnchorThatReadsTheCollectionSeesTheLockedState() public {
        LockReadingAnchor reader = new LockReadingAnchor();
        uint256 id = _imd(alice);
        _lockExternal(alice, id, address(reader));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
        _assertCounts(0, 0, 0, 0);
    }

    function test_RevertWhen_AnchorCallsBackToUnlock() public {
        LockReentrantAnchor re = new LockReentrantAnchor(guild);
        uint256 id = _proof(alice);
        _lockExternal(alice, id, address(re));
        // The callback is refused (the anchor is not the owner, and the ask is a STATICCALL), and the
        // anchor's revert bubbles up, so the unlock fails as a whole.
        vm.expectRevert();
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(re));
        _assertCounts(0, 1, 0, 0);
    }

    function test_AnchorThatSwallowsAFailedCallbackUnlocksOnce() public {
        LockReentrantAnchor re = new LockReentrantAnchor(guild);
        re.setMode(1, 0);
        uint256 id = _proof(alice);
        uint256 other = _proof(alice);
        _lockBadge(alice, other);
        _lockExternal(alice, id, address(re));
        _assertCounts(0, 2, 0, 0);
        vm.recordLogs();
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 2);
        logs.expectLog(0, address(guild), IERC5192.Unlocked.selector, id);
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_AnchorWritesItsOwnStorage() public {
        LockReentrantAnchor re = new LockReentrantAnchor(guild);
        re.setMode(2, 0);
        uint256 id = _proof(alice);
        _lockExternal(alice, id, address(re));
        vm.expectRevert();
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        assertEq(re.calls(), 0);
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_AnchorCallsBackToLockAnotherBadge() public {
        LockReentrantAnchor re = new LockReentrantAnchor(guild);
        uint256 id = _proof(alice);
        uint256 anchorsOwn = _proof(address(re));
        re.setMode(3, anchorsOwn);
        _lockExternal(alice, id, address(re));
        vm.expectRevert();
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(anchorsOwn, GuildCaspr12K.LockState.UNLOCKED, address(0));
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(re));
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_StrangerUnlocksExternalEvenIfAnchorSaysYes() public {
        uint256 id = _proof(alice);
        _lockExternal(alice, id, address(yes));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, stranger));
        vm.prank(stranger);
        guild.unlockFromExternalBadge(id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, address(yes)));
        vm.prank(address(yes));
        guild.unlockFromExternalBadge(id);
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_AnchorHasNoCode() public {
        uint256 id = _proof(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidAnchor.selector, address(0)));
        _lockExternal(alice, id, address(0));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidAnchor.selector, bob));
        _lockExternal(alice, id, bob);
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
        _assertCounts(0, 0, 0, 0);
    }

    function test_RevertWhen_LockToExternalWhileLocked() public {
        LockSwitchAnchor other = new LockSwitchAnchor(true);
        uint256 id = _proof(alice);
        _lockBadge(alice, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        _lockExternal(alice, id, address(yes));
        _unlockBadge(alice, id);

        _lockExternal(alice, id, address(yes));
        // Same anchor twice, another anchor, and the holder lock: all refused.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        _lockExternal(alice, id, address(yes));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        _lockExternal(alice, id, address(other));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        _lockBadge(alice, id);
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(yes));
        _assertCounts(0, 1, 0, 0);
    }

    function test_RevertWhen_UnlockCallDoesNotMatchTheLock() public {
        uint256 id = _proof(alice);
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, GuildCaspr12K.LockState.UNLOCKED)
        );
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);

        _lockBadge(alice, id);
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, GuildCaspr12K.LockState.HOLDER_BADGE)
        );
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.HOLDER_BADGE, address(0));
    }

    function test_SwitchingLockKindsGoesThroughUnlocked() public {
        LockSwitchAnchor second = new LockSwitchAnchor(true);
        uint256 id = _imd(alice);
        _lockExternal(alice, id, address(yes));
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
        _lockExternal(alice, id, address(second));
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(second));
        // The old anchor saying no now matters not: only the current anchor is asked.
        yes.setAnswer(false);
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        _lockBadge(alice, id);
        _assertState(id, GuildCaspr12K.LockState.HOLDER_BADGE, address(0));
        _assertCounts(1, 0, 0, 0);
    }

    function test_LockStateIsPerBadge() public {
        uint256 a = _proof(alice);
        uint256 b = _proof(alice);
        _lockBadge(alice, a);
        _assertState(b, GuildCaspr12K.LockState.UNLOCKED, address(0));
        vm.prank(alice);
        guild.transferFrom(alice, bob, b);
        _assertState(a, GuildCaspr12K.LockState.HOLDER_BADGE, address(0));
        _assertCounts(0, 1, 0, 0);
    }
}

library LockTransitionsLib {
    /// @dev Log `i` is the one-argument, unindexed event `selector` from `emitter` for `tokenId`.
    function expectLog(Vm.Log[] memory logs, uint256 i, address emitter, bytes32 selector, uint256 tokenId)
        internal
        pure
    {
        require(logs[i].emitter == emitter, "emitter");
        require(logs[i].topics.length == 1 && logs[i].topics[0] == selector, "selector");
        require(abi.decode(logs[i].data, (uint256)) == tokenId, "tokenId");
    }
}
