// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

contract RefusingAnchor is IExternalBadgeAnchor {
    function canUnlock(address, uint256, address) external pure returns (bool) {
        return false;
    }
}

contract RecoveryHardeningTest is ScoreTestBase {
    address private g1;
    address private g2;
    address private g3;
    address private destination;

    function setUp() public override {
        super.setUp();
        g1 = makeAddr("guardian one");
        g2 = makeAddr("guardian two");
        g3 = makeAddr("guardian three");
        destination = makeAddr("recovery destination");
        vm.prank(alice);
        guild.setGuardians([g1, g2, g3]);
    }

    function _proof(address player) private returns (uint256) {
        vm.prank(player);
        return guild.mintProofHouse();
    }

    function _approve(address guardian, address to) private {
        vm.prank(guardian);
        guild.initiateOrApproveRecovery(alice, to);
    }

    function _schedule(address to) private returns (uint256 readyAt) {
        _approve(g1, to);
        _approve(g2, to);
        (, readyAt) = guild.recoveryOf(alice);
    }

    function _one(uint256 id) private pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = id;
    }

    function _execute(uint256[] memory ids, bool batch) private {
        vm.prank(destination);
        if (batch) guild.executeBadgeRecoveryBatch(alice, ids);
        else guild.executeBadgeRecovery(alice, ids);
    }

    function testFuzz_ReadyAndExpiryBoundariesForBothEntrypoints(uint256 offset, bool batch) public {
        uint256 id = _proof(alice);
        uint256 readyAt = _schedule(destination);
        assertEq(guild.RECOVERY_WINDOW(), 7 days);
        (uint256 expiresAt, uint256 maxId) = guild.recoveryBounds(alice);
        assertEq(expiresAt, readyAt + 7 days);
        assertEq(maxId, id);
        uint256 target = readyAt - 1 + bound(offset, 0, 7 days + 2);
        vm.warp(target);
        if (target < readyAt) vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryNotReady.selector, readyAt));
        else if (target > expiresAt) vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryExpired.selector, expiresAt));
        _execute(_one(id), batch);
        bool success = target >= readyAt && target <= expiresAt;
        assertEq(guild.ownerOf(id), success ? destination : alice);
        assertEq(guild.epoch(alice), success && !batch ? 2 : 1);
    }

    function test_ExactExpirySucceedsAndNextSecondFailsForBothPaths() public {
        _proof(alice);
        _proof(alice);
        _proof(alice);
        uint256 readyAt = _schedule(destination);
        vm.warp(readyAt + 7 days);
        _execute(_one(1), true);
        uint256 snap = vm.snapshotState();
        _execute(_one(2), false);
        assertEq(guild.ownerOf(2), destination);
        vm.revertToState(snap);
        vm.warp(readyAt + 7 days + 1);
        vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryExpired.selector, readyAt + 7 days));
        _execute(_one(2), true);
        vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryExpired.selector, readyAt + 7 days));
        _execute(_one(2), false);
        assertEq(guild.ownerOf(1), destination);
        assertEq(guild.ownerOf(2), alice);
    }

    function test_SnapshotIsAtQuorumNotFirstApprovalOrExecution() public {
        uint256 first = _proof(alice);
        _approve(g1, destination);
        uint256 beforeQuorum = _proof(alice);
        _approve(g2, destination);
        uint256 afterQuorum = _proof(alice);
        (, uint256 readyAt) = guild.recoveryOf(alice);
        (, uint256 maxId) = guild.recoveryBounds(alice);
        assertEq(maxId, beforeQuorum);
        vm.warp(readyAt);
        _execute(_one(first), true);
        _execute(_one(beforeQuorum), true);
        vm.expectRevert(abi.encodeWithSelector(Guild.TokenAfterRecoverySnapshot.selector, afterQuorum, beforeQuorum));
        _execute(_one(afterQuorum), true);
        vm.expectRevert(abi.encodeWithSelector(Guild.TokenAfterRecoverySnapshot.selector, afterQuorum, beforeQuorum));
        _execute(_one(afterQuorum), false);
        assertEq(guild.ownerOf(afterQuorum), alice);
    }

    function testFuzz_PostScheduleMintRejectsWholeListAtomically(bool batch, uint8 extra) public {
        uint256 oldId = _proof(alice);
        uint256 readyAt = _schedule(destination);
        uint256 newId;
        for (uint256 i; i <= extra % 8; ++i) {
            newId = _proof(alice);
        }
        vm.warp(readyAt);
        uint256[] memory ids = new uint256[](2);
        ids[0] = oldId;
        ids[1] = newId;
        vm.expectRevert(abi.encodeWithSelector(Guild.TokenAfterRecoverySnapshot.selector, newId, oldId));
        _execute(ids, batch);
        assertEq(guild.ownerOf(oldId), alice);
        assertEq(guild.ownerOf(newId), alice);
        assertEq(guild.epoch(alice), 1);
        (address to,) = guild.recoveryOf(alice);
        assertEq(to, destination);
    }

    function test_BatchesAndExtraApprovalsNeverExtendScopeOrExpiry() public {
        _proof(alice);
        _proof(alice);
        uint256 readyAt = _schedule(destination);
        vm.warp(readyAt);
        _execute(_one(1), true);
        uint256 newer = _proof(alice);
        _approve(g1, destination);
        _approve(g3, destination);
        (uint256 expiresAt, uint256 maxId) = guild.recoveryBounds(alice);
        assertEq(expiresAt, readyAt + 7 days);
        assertEq(maxId, 2);
        vm.expectRevert(abi.encodeWithSelector(Guild.TokenAfterRecoverySnapshot.selector, newer, maxId));
        _execute(_one(newer), true);
        vm.warp(expiresAt);
        _execute(_one(2), true);
        (uint256 afterExpiry, uint256 afterMax) = guild.recoveryBounds(alice);
        assertEq(afterExpiry, expiresAt);
        assertEq(afterMax, maxId);
    }

    function test_ExpiredRecoveryNeedsTwoFreshVotesAndFreshDelayEvenForSameDestination() public {
        _proof(alice);
        uint256 readyAt = _schedule(destination);
        _approve(g1, destination);
        _approve(g2, destination);
        uint256 newer = _proof(alice);
        vm.warp(readyAt + 7 days + 1);
        _approve(g3, destination);
        assertEq(guild.epoch(alice), 2);
        (address to, uint256 ready) = guild.recoveryOf(alice);
        assertEq(to, address(0));
        assertEq(ready, 0);
        assertEq(guild.recoveryApprovalOf(alice, g1), address(0));
        assertEq(guild.recoveryApprovalOf(alice, g2), address(0));
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, alice));
        _execute(_one(newer), true);
        _approve(g1, destination);
        (, ready) = guild.recoveryOf(alice);
        (uint256 expiry, uint256 maxId) = guild.recoveryBounds(alice);
        assertEq(ready, vm.getBlockTimestamp() + 2 days);
        assertEq(expiry, ready + 7 days);
        assertEq(maxId, newer);
        vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryNotReady.selector, ready));
        _execute(_one(newer), false);
        vm.warp(ready);
        _execute(_one(newer), false);
        assertEq(guild.ownerOf(newer), destination);
    }

    function test_NewDestinationRequiresFreshQuorumAndResnapshots() public {
        _proof(alice);
        uint256 oldReady = _schedule(destination);
        uint256 newer = _proof(alice);
        address nextDestination = makeAddr("replacement destination");
        vm.warp(oldReady);
        _approve(g1, nextDestination);
        (address to,) = guild.recoveryOf(alice);
        assertEq(to, destination);
        _approve(g3, nextDestination);
        (, uint256 ready) = guild.recoveryOf(alice);
        (, uint256 maxId) = guild.recoveryBounds(alice);
        assertEq(ready, oldReady + 2 days);
        assertEq(maxId, newer);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotNewWallet.selector, destination, nextDestination));
        _execute(_one(1), true);
        destination = nextDestination;
        vm.warp(ready);
        _execute(_one(newer), false);
    }

    function test_BatchPreservesLockedDidLabelAndCountsAndClearsApproval() public {
        string memory did = "did:plc:abcdefghijklmnopqrstuvwx";
        RefusingAnchor anchor = new RefusingAnchor();
        vm.startPrank(alice);
        uint256 id = guild.mintAtprotoBridge(did);
        guild.setSwornTileLabel(id, keccak256("tile label"));
        guild.approve(bob, id);
        guild.lockToExternalBadge(id, address(anchor));
        vm.stopPrank();
        uint256 weight = guild.activeWeightWad(id);
        uint256 readyAt = _schedule(destination);
        vm.warp(readyAt);
        _execute(_one(id), true);
        assertEq(guild.ownerOf(id), destination);
        assertEq(guild.getApproved(id), address(0));
        assertTrue(guild.locked(id));
        assertEq(guild.externalAnchorOf(id), address(anchor));
        assertEq(guild.atDidOf(id), did);
        assertEq(guild.tokenIdOfDid(did), id);
        assertEq(guild.tileLabelOf(id), keccak256("tile label"));
        assertEq(guild.activeWeightWad(id), weight);
        assertEq(guild.cohortLockedCount(Guild.Cohort.ATPROTO_BRIDGE), 1);
        vm.prank(destination);
        vm.expectRevert(abi.encodeWithSelector(Guild.AnchorRefusedUnlock.selector, id, address(anchor)));
        guild.unlockFromExternalBadge(id);
    }

    function test_EmptyDuplicateNonOwnedListsAndCancelFailWithoutPartialMovement() public {
        _proof(alice);
        _proof(bob);
        uint256 readyAt = _schedule(destination);
        vm.warp(readyAt);
        vm.expectRevert(Guild.EmptyTokenList.selector);
        _execute(new uint256[](0), true);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 1;
        ids[1] = 1;
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, alice, 1, destination));
        _execute(ids, true);
        ids[1] = 2;
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, alice, 2, bob));
        _execute(ids, true);
        assertEq(guild.ownerOf(1), alice);
        vm.prank(alice);
        guild.cancelRecovery();
        (uint256 expiry, uint256 cutoff) = guild.recoveryBounds(alice);
        assertEq(expiry, 0);
        assertEq(cutoff, 0);
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, alice));
        _execute(_one(1), true);
    }

    function test_ZeroSnapshotCannotSweepFirstMint() public {
        uint256 readyAt = _schedule(destination);
        uint256 id = _proof(alice);
        vm.warp(readyAt);
        vm.expectRevert(abi.encodeWithSelector(Guild.TokenAfterRecoverySnapshot.selector, id, 0));
        _execute(_one(id), true);
    }

    function test_LoneApprovalLapsesAfterTheRecoveryWindow() public {
        uint256 id = _proof(alice);
        _approve(g1, destination);
        assertEq(guild.recoveryApprovalOf(alice, g1), destination);

        // Counted through the last second of the window: the second vote there still schedules.
        uint256 snapshot = vm.snapshotState();
        vm.warp(block.timestamp + 7 days);
        assertEq(guild.recoveryApprovalOf(alice, g1), destination);
        _approve(g2, destination);
        (address scheduled,) = guild.recoveryOf(alice);
        assertEq(scheduled, destination);
        vm.revertToState(snapshot);

        // One second later the old vote no longer counts, however long ago it was cast.
        vm.warp(block.timestamp + 7 days + 1);
        assertEq(guild.recoveryApprovalOf(alice, g1), address(0));
        vm.warp(block.timestamp + 1095 days);
        _approve(g2, destination);
        (scheduled,) = guild.recoveryOf(alice);
        assertEq(scheduled, address(0));
        (uint256 expiresAt, uint256 maxId) = guild.recoveryBounds(alice);
        assertEq(expiresAt, 0);
        assertEq(maxId, 0);
        vm.prank(destination);
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, alice));
        guild.executeBadgeRecovery(alice, _one(id));

        // The lapsed guardian may approve the same wallet again; with g2's live vote that is a quorum.
        _approve(g1, destination);
        uint256 readyAt;
        (scheduled, readyAt) = guild.recoveryOf(alice);
        assertEq(scheduled, destination);
        assertEq(readyAt, block.timestamp + 2 days);
        assertEq(guild.epoch(alice), 1);
        vm.warp(readyAt);
        _execute(_one(id), false);
        assertEq(guild.ownerOf(id), destination);
    }

    function test_LiveApprovalCannotBeRepeatedButALapsedOneCan() public {
        _approve(g1, destination);
        vm.warp(block.timestamp + 7 days);
        vm.prank(g1);
        vm.expectRevert(abi.encodeWithSelector(Guild.AlreadyApproved.selector, g1, destination));
        guild.initiateOrApproveRecovery(alice, destination);
        vm.warp(block.timestamp + 1);
        _approve(g1, destination);
        assertEq(guild.recoveryApprovalOf(alice, g1), destination);
        (address scheduled,) = guild.recoveryOf(alice);
        assertEq(scheduled, address(0));
    }

    function test_LapsedLeftoverVoteCannotHelpReplaceALiveSchedule() public {
        address other = makeAddr("other destination");
        uint256 start = block.timestamp;
        uint256 readyAt = _schedule(destination);
        _approve(g3, other);
        // The schedule lives until readyAt + 7 days; g3's vote for another wallet only until start + 7 days.
        vm.warp(start + 7 days + 1);
        assertEq(guild.recoveryApprovalOf(alice, g3), address(0));
        _approve(g1, other);
        (address scheduled, uint256 unchangedReadyAt) = guild.recoveryOf(alice);
        assertEq(scheduled, destination);
        assertEq(unchangedReadyAt, readyAt);
        // A second fresh vote does replace it, with a fresh delay.
        _approve(g2, other);
        (scheduled, unchangedReadyAt) = guild.recoveryOf(alice);
        assertEq(scheduled, other);
        assertEq(unchangedReadyAt, block.timestamp + 2 days);
    }

    function test_ApprovalViewMatchesWhatTheNextVoteCountsAfterExpiry() public {
        address other = makeAddr("other destination");
        uint256 readyAt = _schedule(destination);
        // Cast late in the schedule, so only the schedule's expiry can void it below.
        vm.warp(readyAt + 6 days);
        _approve(g3, other);
        assertEq(guild.recoveryApprovalOf(alice, g3), other);
        vm.warp(readyAt + 7 days);
        assertEq(guild.recoveryApprovalOf(alice, g3), other);

        vm.warp(readyAt + 7 days + 1);
        // The schedule has expired: its epoch's votes are void and the view says so before any write.
        assertEq(guild.recoveryApprovalOf(alice, g3), address(0));
        assertEq(guild.epoch(alice), 1);
        _approve(g1, other);
        assertEq(guild.epoch(alice), 2);
        assertEq(guild.recoveryApprovalOf(alice, g3), address(0));
        assertEq(guild.recoveryApprovalOf(alice, g1), other);
        (address scheduled,) = guild.recoveryOf(alice);
        assertEq(scheduled, address(0));
    }

    function testFuzz_SecondVoteSchedulesOnlyWhileTheFirstStillCounts(uint256 gap) public {
        gap = bound(gap, 0, 30 days);
        _approve(g1, destination);
        vm.warp(block.timestamp + gap);
        _approve(g3, destination);
        (address scheduled, uint256 readyAt) = guild.recoveryOf(alice);
        bool counted = gap <= guild.RECOVERY_WINDOW();
        assertEq(scheduled, counted ? destination : address(0));
        assertEq(readyAt, counted ? block.timestamp + 2 days : 0);
        assertEq(guild.recoveryApprovalOf(alice, g1), address(0));
        // Used up by the quorum, or still standing alone.
        assertEq(guild.recoveryApprovalOf(alice, g3), counted ? address(0) : destination);
    }
}
