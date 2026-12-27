// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {IERC4906} from "../../src/interfaces/IERC4906.sol";
import {LockBase, LockSwitchAnchor} from "./LockBase.sol";

/// @notice setSwornTileLabel, tileLabelOf and stackedAvatarHash, around locks.
contract LockLabelsAvatarTest is LockBase {
    bytes32 internal constant LABEL_A = keccak256("north-wall");
    bytes32 internal constant LABEL_B = keccak256("south-gate");

    function _setLabel(address caller, uint256 id, bytes32 label) internal {
        vm.prank(caller);
        guild.setSwornTileLabel(id, label);
    }

    function _list(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (a, b, c);
    }

    function _expected(uint256[] memory ids) internal view returns (bytes32) {
        uint8[] memory faces = new uint8[](ids.length);
        bytes32[] memory labels = new bytes32[](ids.length);
        for (uint256 i; i < ids.length; ++i) {
            faces[i] = guild.casprFaceOf(ids[i]);
            labels[i] = guild.tileLabelOf(ids[i]);
        }
        return keccak256(abi.encode(ids, faces, labels));
    }

    // Tile labels --------------------------------------------------------------------------------

    function test_LabelStartsZero() public {
        for (uint8 c; c < 4; ++c) {
            assertEq(guild.tileLabelOf(_mint(GuildCaspr12K.Cohort(c), alice)), bytes32(0));
        }
    }

    function test_SetLabelUnlockedAndInEveryLockState() public {
        uint256 id = _proof(alice);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.TileLabelSet(id, LABEL_A);
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
        _setLabel(alice, id, LABEL_A);
        assertEq(guild.tileLabelOf(id), LABEL_A);

        _lockBadge(alice, id);
        _setLabel(alice, id, LABEL_B);
        assertEq(guild.tileLabelOf(id), LABEL_B);
        _unlockBadge(alice, id);

        LockSwitchAnchor anchor = new LockSwitchAnchor(false);
        _lockExternal(alice, id, address(anchor));
        _setLabel(alice, id, LABEL_A);
        assertEq(guild.tileLabelOf(id), LABEL_A);
        // Setting a label neither unlocks nor moves the count.
        _assertState(id, GuildCaspr12K.LockState.EXTERNAL_LOCKED, address(anchor));
        _assertCounts(0, 1, 0, 0);
    }

    function test_LabelSurvivesLockAndUnlock() public {
        uint256 id = _imd(alice);
        _setLabel(alice, id, LABEL_A);
        _lockBadge(alice, id);
        assertEq(guild.tileLabelOf(id), LABEL_A);
        _unlockBadge(alice, id);
        assertEq(guild.tileLabelOf(id), LABEL_A);
    }

    function test_ZeroClearsAndSameLabelTwiceIsHarmless() public {
        uint256 id = _proof(alice);
        _setLabel(alice, id, LABEL_A);
        _setLabel(alice, id, LABEL_A);
        assertEq(guild.tileLabelOf(id), LABEL_A);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.TileLabelSet(id, bytes32(0));
        _setLabel(alice, id, bytes32(0));
        assertEq(guild.tileLabelOf(id), bytes32(0));
    }

    function test_RevertWhen_LabelSetByStrangerOrOperator() public {
        uint256 id = _proof(alice);
        vm.startPrank(alice);
        guild.approve(bob, id);
        guild.setApprovalForAll(carol, true);
        vm.stopPrank();
        address[3] memory others = [stranger, bob, carol];
        for (uint256 i; i < 3; ++i) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, others[i]));
            _setLabel(others[i], id, LABEL_A);
        }
        _lockBadge(alice, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, stranger));
        _setLabel(stranger, id, LABEL_A);
        assertEq(guild.tileLabelOf(id), bytes32(0));
    }

    function test_RevertWhen_LabelOfUnmintedId() public {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        _setLabel(alice, 1, LABEL_A);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        guild.tileLabelOf(1);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0));
        guild.tileLabelOf(0);
    }

    function test_LabelFollowsTheBadgeAndOnlyTheNewOwnerSetsIt() public {
        uint256 id = _proof(alice);
        _setLabel(alice, id, LABEL_A);
        vm.prank(alice);
        guild.transferFrom(alice, bob, id);
        assertEq(guild.tileLabelOf(id), LABEL_A);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, alice));
        _setLabel(alice, id, LABEL_B);
        _setLabel(bob, id, LABEL_B);
        assertEq(guild.tileLabelOf(id), LABEL_B);
    }

    // stackedAvatarHash --------------------------------------------------------------------------

    function test_SameListSameHash() public {
        uint256 a = _proof(alice);
        uint256 b = _imd(bob);
        uint256 c = _bridge(carol);
        _setLabel(alice, a, LABEL_A);
        uint256[] memory ids = _list(a, b, c);
        bytes32 h = guild.stackedAvatarHash(ids);
        assertEq(h, guild.stackedAvatarHash(_list(a, b, c)));
        assertEq(h, _expected(ids));
        // Locks, unlocks and transfers change neither face nor label, so not the hash.
        _lockBadge(alice, a);
        _lockExternal(bob, b, address(new LockSwitchAnchor(true)));
        assertEq(guild.stackedAvatarHash(ids), h);
        _unlockBadge(alice, a);
        vm.prank(carol);
        guild.transferFrom(carol, stranger, c);
        assertEq(guild.stackedAvatarHash(ids), h);
    }

    function test_AnotherOrderAnotherHash() public {
        uint256 a = _proof(alice);
        uint256 b = _proof(alice);
        uint256 c = _proof(alice);
        bytes32 abc = guild.stackedAvatarHash(_list(a, b, c));
        assertNotEq(abc, guild.stackedAvatarHash(_list(c, b, a)));
        assertNotEq(abc, guild.stackedAvatarHash(_list(b, a, c)));
        assertNotEq(abc, guild.stackedAvatarHash(_list(a, c, b)));
        assertEq(guild.stackedAvatarHash(_list(c, b, a)), _expected(_list(c, b, a)));
    }

    function test_LabelChangeChangesTheHash() public {
        uint256 a = _proof(alice);
        uint256 b = _proof(alice);
        uint256[] memory ids = new uint256[](2);
        (ids[0], ids[1]) = (a, b);
        bytes32 before = guild.stackedAvatarHash(ids);
        _setLabel(alice, b, LABEL_A);
        bytes32 labelled = guild.stackedAvatarHash(ids);
        assertNotEq(before, labelled);
        assertEq(labelled, _expected(ids));
        _setLabel(alice, b, bytes32(0));
        assertEq(guild.stackedAvatarHash(ids), before);
    }

    function test_SingleAndRepeatedIds() public {
        uint256 a = _proof(alice);
        uint256[] memory one = new uint256[](1);
        one[0] = a;
        assertEq(guild.stackedAvatarHash(one), _expected(one));
        uint256[] memory twice = _list(a, a, a);
        assertEq(guild.stackedAvatarHash(twice), _expected(twice));
        assertNotEq(guild.stackedAvatarHash(one), guild.stackedAvatarHash(twice));
    }

    function test_RevertWhen_StackHasAnUnknownToken() public {
        uint256 a = _proof(alice);
        uint256 b = _proof(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 99));
        guild.stackedAvatarHash(_list(a, 99, b));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0));
        guild.stackedAvatarHash(_list(0, a, b));
    }

    function test_RevertWhen_StackIsEmpty() public {
        vm.expectRevert(GuildCaspr12K.EmptyTokenList.selector);
        guild.stackedAvatarHash(new uint256[](0));
    }
}
