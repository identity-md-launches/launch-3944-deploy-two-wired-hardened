// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {LockBase, LockSwitchAnchor} from "./LockBase.sol";

contract LockReceiver is IERC721Receiver {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @notice A locked badge, in either locked state, refuses every ERC-721 transfer path.
contract LockTransfersTest is LockBase {
    LockSwitchAnchor internal yes;
    LockReceiver internal receiver;

    function setUp() public override {
        super.setUp();
        yes = new LockSwitchAnchor(true);
        receiver = new LockReceiver();
    }

    /// @dev Tries every transfer path as owner, approved and operator. All must revert BadgeLocked.
    function _assertEveryTransferRefused(uint256 id) internal {
        bytes memory err = abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id);
        address[3] memory callers = [alice, bob, carol];
        address[3] memory targets = [stranger, address(receiver), alice];
        for (uint256 i; i < 3; ++i) {
            for (uint256 j; j < 3; ++j) {
                vm.expectRevert(err);
                vm.prank(callers[i]);
                guild.transferFrom(alice, targets[j], id);

                vm.expectRevert(err);
                vm.prank(callers[i]);
                guild.safeTransferFrom(alice, targets[j], id);

                vm.expectRevert(err);
                vm.prank(callers[i]);
                guild.safeTransferFrom(alice, targets[j], id, "data");
            }
        }
        assertEq(guild.ownerOf(id), alice);
        assertEq(guild.balanceOf(alice), 1);
    }

    function _approveBoth(uint256 id) internal {
        vm.startPrank(alice);
        guild.approve(bob, id);
        guild.setApprovalForAll(carol, true);
        vm.stopPrank();
    }

    function test_HolderBadgeRefusesEveryTransfer() public {
        for (uint8 c; c < 4; ++c) {
            uint256 id = _mint(GuildCaspr12K.Cohort(c), alice);
            _approveBoth(id);
            _lockBadge(alice, id);
            _assertEveryTransferRefused(id);
            _unlockBadge(alice, id);
            vm.prank(alice);
            guild.transferFrom(alice, stranger, id);
        }
    }

    function test_ExternalLockRefusesEveryTransfer() public {
        uint256 id = _bridge(alice);
        _approveBoth(id);
        _lockExternal(alice, id, address(yes));
        _assertEveryTransferRefused(id);
        // Even the anchor itself cannot move it.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        vm.prank(address(yes));
        guild.transferFrom(alice, address(yes), id);
    }

    function test_UnlockedBadgeTradesOnEveryPath() public {
        uint256 id = _proof(alice);
        vm.prank(alice);
        guild.transferFrom(alice, bob, id);
        vm.prank(bob);
        guild.safeTransferFrom(bob, address(receiver), id);
        assertEq(guild.ownerOf(id), address(receiver));

        uint256 id2 = _proof(alice);
        vm.prank(alice);
        guild.safeTransferFrom(alice, carol, id2, "x");
        assertEq(guild.ownerOf(id2), carol);
    }

    function test_ApprovalsGivenWhileLockedActAfterUnlock() public {
        uint256 id = _proof(alice);
        _lockBadge(alice, id);
        _approveBoth(id);
        assertEq(guild.getApproved(id), bob);
        assertTrue(guild.isApprovedForAll(alice, carol));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        vm.prank(bob);
        guild.transferFrom(alice, bob, id);
        _unlockBadge(alice, id);
        vm.prank(bob);
        guild.transferFrom(alice, bob, id);
        assertEq(guild.ownerOf(id), bob);
        // Approvals cleared by the transfer; the new owner sees it unlocked and without weight.
        assertEq(guild.getApproved(id), address(0));
        _assertState(id, GuildCaspr12K.LockState.UNLOCKED, address(0));
        assertEq(guild.activeWeightWad(id), 0);
    }

    function test_LockedBadgeDoesNotBlockOtherBadgesOfTheHolder() public {
        uint256 lockedId = _proof(alice);
        uint256 freeId = _proof(alice);
        _lockBadge(alice, lockedId);
        vm.prank(alice);
        guild.transferFrom(alice, bob, freeId);
        assertEq(guild.ownerOf(freeId), bob);
        assertEq(guild.ownerOf(lockedId), alice);
    }

    function test_RefusedTransferLeavesCountsAndStateAlone() public {
        uint256 id = _leader(alice);
        _lockBadge(alice, id);
        uint256 weight = guild.activeWeightWad(id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        vm.prank(alice);
        guild.transferFrom(alice, bob, id);
        _assertCounts(0, 0, 1, 0);
        _assertState(id, GuildCaspr12K.LockState.HOLDER_BADGE, address(0));
        assertEq(guild.activeWeightWad(id), weight);
    }

    function testFuzz_LockedBadgeRefusesTransferToAnyone(address to, bool external_) public {
        vm.assume(to != address(0));
        uint256 id = _proof(alice);
        if (external_) _lockExternal(alice, id, address(yes));
        else _lockBadge(alice, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        vm.prank(alice);
        guild.transferFrom(alice, to, id);
    }
}
