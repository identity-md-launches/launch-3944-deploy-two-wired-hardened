// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {IERC4906} from "../../src/interfaces/IERC4906.sol";
import {IERC5192} from "../../src/interfaces/IERC5192.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";
import {CasprFaces} from "../../src/lib/CasprFaces.sol";

/// @dev Permits one exact (collection, tokenId, caller), so a wrong argument is refused.
contract MockAnchor is IExternalBadgeAnchor {
    address internal collection;
    uint256 internal tokenId;
    address internal caller;

    function permit(address collection_, uint256 tokenId_, address caller_) external {
        (collection, tokenId, caller) = (collection_, tokenId_, caller_);
    }

    function canUnlock(address collection_, uint256 tokenId_, address caller_) external view returns (bool) {
        return collection_ == collection && tokenId_ == tokenId && caller_ == caller;
    }
}

contract GuildCaspr12KTest is Test {
    string internal constant DID_A = "did:plc:abcdefghijklmnopqrstuvwx";
    string internal constant DID_B = "did:plc:yz234567yz234567yz234567";

    GuildCaspr12K internal guild;
    QualificationStub internal hook;
    MockAnchor internal anchor;

    address internal authority = makeAddr("authority");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal newWallet = makeAddr("newWallet");
    address internal otherWallet = makeAddr("otherWallet");
    address internal g1 = makeAddr("g1");
    address internal g2 = makeAddr("g2");
    address internal g3 = makeAddr("g3");

    function setUp() public {
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
        anchor = new MockAnchor();
    }

    // Helpers -------------------------------------------------------------------------------------

    function _imd(address to) internal returns (uint256) {
        vm.prank(authority);
        return guild.mintImdExclusive(to);
    }

    function _proof(address to) internal returns (uint256) {
        vm.prank(to);
        return guild.mintProofHouse();
    }

    function _leader(address to) internal returns (uint256) {
        vm.startPrank(to);
        hook.postMockScore(1);
        uint256 id = guild.mintGameLeader();
        vm.stopPrank();
        return id;
    }

    function _bridge(address to, string memory did) internal returns (uint256) {
        vm.prank(to);
        return guild.mintAtprotoBridge(did);
    }

    function _lock(address owner, uint256 id) internal {
        vm.prank(owner);
        guild.lockAsBadge(id);
    }

    function _lockExternal(address owner, uint256 id) internal {
        vm.prank(owner);
        guild.lockToExternalBadge(id, address(anchor));
    }

    function _nameGuardians(address wallet) internal {
        vm.prank(wallet);
        guild.setGuardians([g1, g2, g3]);
    }

    function _approve(address guardian, address to) internal {
        vm.prank(guardian);
        guild.initiateOrApproveRecovery(alice, to);
    }

    function _schedule() internal {
        _nameGuardians(alice);
        _approve(g1, newWallet);
        _approve(g2, newWallet);
    }

    function _list(uint256 a) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = a;
    }

    function _list(uint256 a, uint256 b) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](2);
        (ids[0], ids[1]) = (a, b);
    }

    function _state(uint256 id) internal view returns (uint8) {
        return uint8(guild.lockStateOf(id));
    }

    function _expectNonexistent(uint256 id) internal {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
    }

    // Constructor and constants -------------------------------------------------------------------

    function test_ConstructorSetsEverything() public view {
        assertEq(guild.name(), "CASPr Guild Badges");
        assertEq(guild.symbol(), "CASPR");
        assertEq(address(guild.scoreboardHook()), address(hook));
        assertEq(guild.authority(), authority);
        assertEq(guild.totalSupply(), 0);
        assertEq(guild.COHORT_CAP(), 3000);
        assertEq(guild.IMD_BUCKET_BPS(), 200);
        assertEq(guild.CORE_BUCKET_BPS(), 9800);
        assertEq(guild.RECOVERY_QUORUM(), 2);
        assertEq(guild.RECOVERY_DELAY(), 2 days);
        assertLe(address(guild).code.length, 24_576);
    }

    function test_RevertWhen_ConstructorGetsZero() public {
        vm.expectRevert(GuildCaspr12K.ZeroAddress.selector);
        new GuildCaspr12K(address(0), authority);
        vm.expectRevert(GuildCaspr12K.ZeroAddress.selector);
        new GuildCaspr12K(address(hook), address(0));
    }

    function test_SupportsInterface() public view {
        assertTrue(guild.supportsInterface(0x01ffc9a7));
        assertTrue(guild.supportsInterface(0x80ac58cd));
        assertTrue(guild.supportsInterface(0x5b5e139f));
        assertTrue(guild.supportsInterface(0x49064906));
        assertTrue(guild.supportsInterface(0xb45a3c0e));
        assertFalse(guild.supportsInterface(0xffffffff));
        assertFalse(guild.supportsInterface(0x00000000));
    }

    function test_RevertWhen_SentEther() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(guild).call{value: 1}("");
        assertFalse(ok);
        (ok,) = address(guild).call{value: 1}(abi.encodeCall(guild.mintProofHouse, ()));
        assertFalse(ok);
    }

    // Minting -------------------------------------------------------------------------------------

    function test_MintImdExclusive() public {
        vm.expectEmit(address(guild));
        emit IERC721.Transfer(address(0), alice, 1);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.BadgeMinted(1, GuildCaspr12K.Cohort.IMD_EXCLUSIVE, 0);
        vm.expectEmit(address(guild));
        emit IERC5192.Unlocked(1);
        uint256 id = _imd(alice);

        assertEq(id, 1);
        assertEq(guild.ownerOf(id), alice);
        assertEq(uint8(guild.cohortOf(id)), 0);
        assertEq(guild.totalSupply(), 1);
        assertEq(guild.cohortMinted(GuildCaspr12K.Cohort.IMD_EXCLUSIVE), 1);
    }

    function test_RevertWhen_MintImdExclusiveNotAuthority() public {
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotAuthority.selector, alice));
        vm.prank(alice);
        guild.mintImdExclusive(alice);
    }

    function test_RevertWhen_MintImdExclusiveToZero() public {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0)));
        vm.prank(authority);
        guild.mintImdExclusive(address(0));
    }

    function test_MintProofHouseIsOpenAndRepeatable() public {
        assertEq(_proof(alice), 1);
        assertEq(_proof(alice), 2);
        assertEq(guild.balanceOf(alice), 2);
        assertEq(uint8(guild.cohortOf(2)), 1);
        assertEq(guild.cohortMinted(GuildCaspr12K.Cohort.PROOF_HOUSE), 2);
    }

    function test_RevertWhen_CohortIsSoldOut() public {
        vm.startPrank(alice);
        for (uint256 i; i < 3000; ++i) {
            guild.mintProofHouse();
        }
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.CohortSoldOut.selector, GuildCaspr12K.Cohort.PROOF_HOUSE));
        guild.mintProofHouse();
        vm.stopPrank();

        assertEq(guild.totalSupply(), 3000);
        assertEq(_imd(alice), 3001);
    }

    function test_MintGameLeader() public {
        uint256 id = _leader(alice);
        assertEq(guild.ownerOf(id), alice);
        assertEq(uint8(guild.cohortOf(id)), 2);
        assertTrue(guild.hasMintedGameLeader(alice));
        assertFalse(guild.hasMintedGameLeader(bob));
        assertEq(guild.cohortMinted(GuildCaspr12K.Cohort.GAME_LEADERS), 1);
    }

    function test_RevertWhen_MintGameLeaderNotQualified() public {
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotQualified.selector, alice));
        vm.prank(alice);
        guild.mintGameLeader();
    }

    function test_RevertWhen_MintGameLeaderTwice() public {
        uint256 id = _leader(alice);
        vm.startPrank(alice);
        guild.transferFrom(alice, bob, id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AlreadyMintedGameLeader.selector, alice));
        guild.mintGameLeader();
        vm.stopPrank();
    }

    function test_MintAtprotoBridge() public {
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.AtDidBound(1, DID_A);
        uint256 id = _bridge(alice, DID_A);
        assertEq(uint8(guild.cohortOf(id)), 3);
        assertEq(guild.atDidOf(id), DID_A);
        assertEq(guild.tokenIdOfDid(DID_A), id);
        assertEq(guild.cohortMinted(GuildCaspr12K.Cohort.ATPROTO_BRIDGE), 1);
    }

    function test_RevertWhen_MintAtprotoBridgeDidInUse() public {
        _bridge(alice, DID_A);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.DidInUse.selector, 1));
        vm.prank(bob);
        guild.mintAtprotoBridge(DID_A);
        assertEq(guild.totalSupply(), 1);
    }

    function test_RevertWhen_DidIsMalformed() public {
        string[10] memory bad = [
            "",
            "did:plc:",
            "did:plc:abcdefghijklmnopqrstuvw",
            "did:plc:abcdefghijklmnopqrstuvwxy",
            "did:web:abcdefghijklmnopqrstuvwx",
            "DID:plc:abcdefghijklmnopqrstuvwx",
            "did:plc:Abcdefghijklmnopqrstuvwx",
            "did:plc:abcdefghijklmnopqrstuvw1",
            "did:plc:abcdefghijklmnopqrstuvw8",
            "did:plc:abcdefghijk\"mnopqrstuvwx"
        ];
        vm.startPrank(alice);
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(GuildCaspr12K.InvalidDid.selector);
            guild.mintAtprotoBridge(bad[i]);
        }
        vm.stopPrank();
    }

    // DIDs and labels -----------------------------------------------------------------------------

    function test_BindAtDidMovesTheBadgeAndFreesTheOldDid() public {
        uint256 id = _bridge(alice, DID_A);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.AtDidBound(id, DID_B);
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
        vm.prank(alice);
        guild.bindAtDid(id, DID_B);

        assertEq(guild.atDidOf(id), DID_B);
        assertEq(guild.tokenIdOfDid(DID_B), id);
        assertEq(guild.tokenIdOfDid(DID_A), 0);
        assertEq(_bridge(bob, DID_A), 2);
    }

    function test_RevertWhen_BindAtDidIsRefused() public {
        uint256 id = _bridge(alice, DID_A);
        uint256 other = _bridge(bob, DID_B);
        uint256 proof = _proof(alice);

        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, bob));
        vm.prank(bob);
        guild.bindAtDid(id, DID_B);

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.DidInUse.selector, other));
        guild.bindAtDid(id, DID_B);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.DidInUse.selector, id));
        guild.bindAtDid(id, DID_A);
        vm.expectRevert(GuildCaspr12K.InvalidDid.selector);
        guild.bindAtDid(id, "did:plc:short");
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotAtprotoBadge.selector, proof));
        guild.bindAtDid(proof, "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa");
        vm.stopPrank();
    }

    function test_SetSwornTileLabel() public {
        uint256 id = _proof(alice);
        bytes32 label = keccak256("label");
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.TileLabelSet(id, label);
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
        vm.startPrank(alice);
        guild.setSwornTileLabel(id, label);
        assertEq(guild.tileLabelOf(id), label);
        guild.setSwornTileLabel(id, 0);
        assertEq(guild.tileLabelOf(id), 0);
        vm.stopPrank();
    }

    function test_RevertWhen_SetSwornTileLabelNotOwner() public {
        uint256 id = _proof(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, bob));
        vm.prank(bob);
        guild.setSwornTileLabel(id, keccak256("label"));
    }

    // Transfers and locks -------------------------------------------------------------------------

    function test_UnlockedBadgeTradesFreely() public {
        uint256 id = _bridge(alice, DID_A);
        vm.startPrank(alice);
        guild.setSwornTileLabel(id, keccak256("label"));
        guild.approve(bob, id);
        vm.stopPrank();
        vm.prank(bob);
        guild.safeTransferFrom(alice, bob, id);
        assertEq(guild.ownerOf(id), bob);
        assertEq(guild.atDidOf(id), "");
        assertEq(guild.tokenIdOfDid(DID_A), 0);
        assertEq(guild.tileLabelOf(id), keccak256("label"));
    }

    function test_LockAsBadge() public {
        uint256 id = _proof(alice);
        assertFalse(guild.locked(id));
        vm.expectEmit(address(guild));
        emit IERC5192.Locked(id);
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
        _lock(alice, id);
        assertTrue(guild.locked(id));
        assertEq(_state(id), 1);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 1);
    }

    function test_RevertWhen_LockAsBadgeNotOwnerEvenIfApproved() public {
        uint256 id = _proof(alice);
        vm.prank(alice);
        guild.setApprovalForAll(bob, true);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, bob));
        vm.prank(bob);
        guild.lockAsBadge(id);
    }

    function test_RevertWhen_LockedTwice() public {
        uint256 id = _proof(alice);
        _lock(alice, id);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        guild.lockAsBadge(id);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        guild.lockToExternalBadge(id, address(anchor));
        vm.stopPrank();
    }

    function test_RevertWhen_TransferringALockedBadge() public {
        uint256 held = _proof(alice);
        uint256 external_ = _proof(alice);
        vm.prank(alice);
        guild.setApprovalForAll(bob, true);
        _lock(alice, held);
        _lockExternal(alice, external_);

        uint256[2] memory ids = [held, external_];
        address[2] memory callers = [alice, bob];
        for (uint256 i; i < 2; ++i) {
            for (uint256 j; j < 2; ++j) {
                vm.startPrank(callers[j]);
                vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, ids[i]));
                guild.transferFrom(alice, bob, ids[i]);
                vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, ids[i]));
                guild.safeTransferFrom(alice, bob, ids[i]);
                vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, ids[i]));
                guild.safeTransferFrom(alice, bob, ids[i], "x");
                vm.stopPrank();
            }
        }
    }

    function test_UnlockFromBadge() public {
        uint256 id = _proof(alice);
        _lock(alice, id);
        vm.expectEmit(address(guild));
        emit IERC5192.Unlocked(id);
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
        vm.startPrank(alice);
        guild.unlockFromBadge(id);
        assertEq(_state(id), 0);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 0);
        guild.transferFrom(alice, bob, id);
        vm.stopPrank();
        assertEq(guild.ownerOf(id), bob);
    }

    function test_RevertWhen_UnlockFromBadgeIsRefused() public {
        uint256 id = _proof(alice);
        vm.startPrank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, GuildCaspr12K.LockState.UNLOCKED)
        );
        guild.unlockFromBadge(id);
        guild.lockToExternalBadge(id, address(anchor));
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, GuildCaspr12K.LockState.EXTERNAL_LOCKED)
        );
        guild.unlockFromBadge(id);
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, bob));
        vm.prank(bob);
        guild.unlockFromBadge(id);
    }

    function test_LockToExternalBadge() public {
        uint256 id = _proof(alice);
        assertEq(guild.externalAnchorOf(id), address(0));
        vm.expectEmit(address(guild));
        emit IERC5192.Locked(id);
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.ExternalAnchorSet(id, address(anchor));
        _lockExternal(alice, id);
        assertTrue(guild.locked(id));
        assertEq(_state(id), 2);
        assertEq(guild.externalAnchorOf(id), address(anchor));
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 1);
    }

    function test_RevertWhen_LockToExternalBadgeIsRefused() public {
        uint256 id = _proof(alice);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidAnchor.selector, address(0)));
        guild.lockToExternalBadge(id, address(0));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidAnchor.selector, bob));
        guild.lockToExternalBadge(id, bob);
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, bob));
        vm.prank(bob);
        guild.lockToExternalBadge(id, address(anchor));
    }

    function test_UnlockFromExternalBadge() public {
        uint256 id = _proof(alice);
        _lockExternal(alice, id);
        anchor.permit(address(guild), id, alice);
        vm.expectEmit(address(guild));
        emit IERC5192.Unlocked(id);
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
        vm.prank(alice);
        guild.unlockFromExternalBadge(id);
        assertEq(_state(id), 0);
        assertEq(guild.externalAnchorOf(id), address(0));
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 0);
    }

    function test_RevertWhen_UnlockFromExternalBadgeIsRefused() public {
        uint256 id = _proof(alice);
        uint256 held = _proof(alice);
        _lockExternal(alice, id);
        _lock(alice, held);

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(anchor)));
        guild.unlockFromExternalBadge(id);
        vm.expectRevert(
            abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, held, GuildCaspr12K.LockState.HOLDER_BADGE)
        );
        guild.unlockFromExternalBadge(held);
        vm.stopPrank();

        // The anchor's word is not enough for anyone but the owner.
        anchor.permit(address(guild), id, bob);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, bob));
        vm.prank(bob);
        guild.unlockFromExternalBadge(id);
    }

    // Weights -------------------------------------------------------------------------------------

    function test_ActiveWeightWad() public {
        uint256 imd1 = _imd(alice);
        uint256 imd2 = _imd(alice);
        uint256 proof = _proof(alice);
        uint256 leader = _leader(alice);
        uint256 bridge = _bridge(alice, DID_A);
        assertEq(guild.activeWeightWad(imd1), 0);
        assertEq(guild.activeWeightWad(proof), 0);

        _lock(alice, imd1);
        assertEq(guild.activeWeightWad(imd1), 2e16);
        _lockExternal(alice, imd2);
        assertEq(guild.activeWeightWad(imd1), 1e16);
        assertEq(guild.activeWeightWad(imd2), 1e16);

        _lock(alice, proof);
        assertEq(guild.activeWeightWad(proof), 98e16);
        _lockExternal(alice, leader);
        assertEq(guild.activeWeightWad(leader), 49e16);
        _lock(alice, bridge);
        assertEq(guild.activeWeightWad(proof), uint256(98e16) / 3);
        assertEq(guild.activeWeightWad(leader), uint256(98e16) / 3);
        assertEq(guild.activeWeightWad(bridge), uint256(98e16) / 3);

        vm.prank(alice);
        guild.unlockFromBadge(proof);
        assertEq(guild.activeWeightWad(proof), 0);
        assertEq(guild.activeWeightWad(bridge), 49e16);
        assertEq(guild.activeWeightWad(imd1), 1e16);
    }

    // Recovery ------------------------------------------------------------------------------------

    function test_SetGuardians() public {
        address[3] memory set = [g1, g2, g3];
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.GuardiansSet(alice, set, 1);
        _nameGuardians(alice);
        address[3] memory got = guild.guardiansOf(alice);
        assertEq(got[0], g1);
        assertEq(got[1], g2);
        assertEq(got[2], g3);
        assertEq(guild.epoch(alice), 1);
        assertEq(guild.epoch(bob), 0);
    }

    function test_RevertWhen_GuardiansAreInvalid() public {
        address[3][5] memory bad = [[g1, address(0), g3], [g1, g2, alice], [g1, g1, g3], [g1, g2, g2], [g1, g2, g1]];
        address[5] memory culprit = [address(0), alice, g1, g2, g1];
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidGuardian.selector, culprit[i]));
            vm.prank(alice);
            guild.setGuardians(bad[i]);
        }
    }

    function test_SecondApprovalStartsTheTimelock() public {
        _nameGuardians(alice);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryApproved(alice, newWallet, g1, 1);
        _approve(g1, newWallet);
        (address to, uint256 readyAt) = guild.recoveryOf(alice);
        assertEq(to, address(0));
        assertEq(readyAt, 0);
        assertEq(guild.recoveryApprovalOf(alice, g1), newWallet);

        uint256 expected = vm.getBlockTimestamp() + 2 days;
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryScheduled(alice, newWallet, 1, expected);
        _approve(g3, newWallet);
        (to, readyAt) = guild.recoveryOf(alice);
        assertEq(to, newWallet);
        assertEq(readyAt, expected);

        // A third approval does not restart the timelock.
        vm.warp(vm.getBlockTimestamp() + 1 days);
        _approve(g2, newWallet);
        (, readyAt) = guild.recoveryOf(alice);
        assertEq(readyAt, expected);
    }

    function test_SplitApprovalsAreNoQuorumAndANewQuorumReplacesTheOld() public {
        _nameGuardians(alice);
        _approve(g1, newWallet);
        _approve(g2, otherWallet);
        (address to,) = guild.recoveryOf(alice);
        assertEq(to, address(0));

        _approve(g3, newWallet);
        vm.warp(vm.getBlockTimestamp() + 1 days);
        // One guardian changing its mind does not stop a scheduled recovery.
        _approve(g3, bob);
        (to,) = guild.recoveryOf(alice);
        assertEq(to, newWallet);

        // Two fresh ones on another wallet replace it, with a fresh timelock.
        _approve(g3, otherWallet);
        (to,) = guild.recoveryOf(alice);
        assertEq(to, newWallet);
        _approve(g1, otherWallet);
        uint256 readyAt;
        (to, readyAt) = guild.recoveryOf(alice);
        assertEq(to, otherWallet);
        assertEq(readyAt, vm.getBlockTimestamp() + 2 days);
    }

    function test_RevertWhen_InitiateOrApproveRecoveryIsRefused() public {
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, alice, g1));
        _approve(g1, newWallet);

        _nameGuardians(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotGuardian.selector, alice, bob));
        _approve(bob, newWallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidNewWallet.selector, address(0)));
        _approve(g1, address(0));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.InvalidNewWallet.selector, alice));
        _approve(g1, alice);
        _approve(g1, newWallet);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AlreadyApproved.selector, g1, newWallet));
        _approve(g1, newWallet);
    }

    function test_CancelRecoveryVoidsApprovals() public {
        uint256 id = _proof(alice);
        _schedule();
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryCancelled(alice, 2);
        vm.prank(alice);
        guild.cancelRecovery();
        assertEq(guild.epoch(alice), 2);
        assertEq(guild.recoveryApprovalOf(alice, g1), address(0));

        vm.warp(vm.getBlockTimestamp() + 2 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        vm.prank(newWallet);
        guild.executeBadgeRecovery(alice, _list(id));

        // One fresh approval is not a quorum, but the wallet can already cancel it.
        _approve(g1, newWallet);
        (address to,) = guild.recoveryOf(alice);
        assertEq(to, address(0));
        vm.prank(alice);
        guild.cancelRecovery();
        assertEq(guild.epoch(alice), 3);
    }

    function test_RevertWhen_CancelRecoveryHasNothingToCancel() public {
        _nameGuardians(alice);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        vm.prank(alice);
        guild.cancelRecovery();
    }

    function test_NewGuardiansVoidOldApprovals() public {
        _schedule();
        _nameGuardians(alice);
        (address to,) = guild.recoveryOf(alice);
        assertEq(to, address(0));
        assertEq(guild.recoveryApprovalOf(alice, g2), address(0));
    }

    function test_ExecuteBadgeRecoveryKeepsLocksAndCounts() public {
        uint256 held = _proof(alice);
        uint256 external_ = _imd(alice);
        uint256 loose = _proof(alice);
        _lock(alice, held);
        _lockExternal(alice, external_);
        vm.prank(alice);
        guild.approve(bob, held);
        _schedule();
        vm.warp(vm.getBlockTimestamp() + 2 days);

        uint256[] memory ids = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (held, external_, loose);
        vm.expectEmit(address(guild));
        emit GuildCaspr12K.RecoveryExecuted(alice, newWallet, 2, ids);
        vm.prank(newWallet);
        guild.executeBadgeRecovery(alice, ids);

        assertEq(guild.balanceOf(alice), 0);
        assertEq(guild.balanceOf(newWallet), 3);
        assertEq(guild.ownerOf(held), newWallet);
        assertEq(_state(held), 1);
        assertEq(_state(external_), 2);
        assertEq(_state(loose), 0);
        assertEq(guild.externalAnchorOf(external_), address(anchor));
        assertEq(guild.getApproved(held), address(0));
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 1);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.IMD_EXCLUSIVE), 1);
        assertEq(guild.epoch(alice), 2);

        vm.prank(newWallet);
        guild.unlockFromBadge(held);
        assertEq(_state(held), 0);
    }

    function test_RevertWhen_ExecuteBadgeRecoveryIsRefused() public {
        uint256 id = _proof(alice);
        uint256 bobs = _proof(bob);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        guild.executeBadgeRecovery(alice, _list(id));

        _schedule();
        uint256 readyAt = vm.getBlockTimestamp() + 2 days;
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, readyAt));
        vm.prank(newWallet);
        guild.executeBadgeRecovery(alice, _list(id));

        vm.warp(readyAt);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, g1, newWallet));
        vm.prank(g1);
        guild.executeBadgeRecovery(alice, _list(id));

        vm.startPrank(newWallet);
        vm.expectRevert(GuildCaspr12K.EmptyTokenList.selector);
        guild.executeBadgeRecovery(alice, new uint256[](0));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, alice, bobs, bob));
        guild.executeBadgeRecovery(alice, _list(id, bobs));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, alice, id, newWallet));
        guild.executeBadgeRecovery(alice, _list(id, id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.TokenAfterRecoverySnapshot.selector, 99, bobs));
        guild.executeBadgeRecovery(alice, _list(99));

        // Refused calls changed nothing. One execution ends the recovery.
        guild.executeBadgeRecovery(alice, _list(id));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        guild.executeBadgeRecovery(alice, _list(id));
        vm.stopPrank();
    }

    // Views ---------------------------------------------------------------------------------------

    function test_FacesComeInTurnAcrossCohorts() public {
        for (uint256 i; i < 20; ++i) {
            uint256 id = i % 2 == 0 ? _imd(alice) : _proof(alice);
            assertEq(guild.casprFaceOf(id), i % 9);
        }
    }

    function test_StackedAvatarHash() public {
        uint256 a = _proof(alice);
        uint256 b = _proof(bob);
        vm.prank(bob);
        guild.setSwornTileLabel(b, keccak256("label"));

        uint8[] memory faces = new uint8[](2);
        bytes32[] memory labels = new bytes32[](2);
        (faces[0], faces[1]) = (0, 1);
        labels[1] = keccak256("label");
        bytes32 hash = guild.stackedAvatarHash(_list(a, b));
        assertEq(hash, keccak256(abi.encode(_list(a, b), faces, labels)));
        assertNotEq(hash, guild.stackedAvatarHash(_list(b, a)));
    }

    function test_RevertWhen_StackedAvatarHashIsRefused() public {
        uint256 id = _proof(alice);
        vm.expectRevert(GuildCaspr12K.EmptyTokenList.selector);
        guild.stackedAvatarHash(new uint256[](0));
        _expectNonexistent(2);
        guild.stackedAvatarHash(_list(id, 2));
    }

    function test_TokenUriShowsAPlainBadge() public {
        uint256 id = _proof(alice);
        assertEq(guild.tokenURI(id), _uri("1", 0, "PROOF_HOUSE", "Gamma", "UNLOCKED", ""));
    }

    function test_TokenUriShowsLockDidAndLabel() public {
        _proof(alice);
        uint256 id = _bridge(alice, DID_A);
        vm.prank(alice);
        guild.setSwornTileLabel(id, bytes32(uint256(0xabc)));
        _lock(alice, id);
        string memory extra = string.concat(
            ',{"trait_type":"AT DID","value":"',
            DID_A,
            '"},{"trait_type":"Tile Label","value":"',
            vm.toString(bytes32(uint256(0xabc))),
            '"}'
        );
        assertEq(guild.tokenURI(id), _uri("2", 1, "ATPROTO_BRIDGE", "Delta", "HOLDER_BADGE", extra));

        vm.startPrank(alice);
        guild.unlockFromBadge(id);
        guild.lockToExternalBadge(id, address(anchor));
        vm.stopPrank();
        assertEq(guild.tokenURI(id), _uri("2", 1, "ATPROTO_BRIDGE", "Delta", "EXTERNAL_LOCKED", extra));
    }

    function test_TokenUriOfTheOtherCohorts() public {
        assertEq(guild.tokenURI(_imd(alice)), _uri("1", 0, "IMD_EXCLUSIVE", "Gamma", "UNLOCKED", ""));
        assertEq(guild.tokenURI(_leader(alice)), _uri("2", 1, "GAME_LEADERS", "Delta", "UNLOCKED", ""));
    }

    function test_TokenUriGasIsUnderTheTransactionCap() public {
        uint256 most;
        for (uint256 i; i < 9; ++i) {
            uint256 id = _proof(alice);
            uint256 before = gasleft();
            guild.tokenURI(id);
            uint256 used = before - gasleft();
            if (used > most) most = used;
        }
        emit log_named_uint("most gas for one tokenURI call", most);
        assertLt(most, 16_777_216);
    }

    function test_RevertWhen_ViewsAskForAMissingBadge() public {
        for (uint256 id; id < 2; ++id) {
            _expectNonexistent(id);
            guild.ownerOf(id);
            _expectNonexistent(id);
            guild.cohortOf(id);
            _expectNonexistent(id);
            guild.casprFaceOf(id);
            _expectNonexistent(id);
            guild.lockStateOf(id);
            _expectNonexistent(id);
            guild.locked(id);
            _expectNonexistent(id);
            guild.externalAnchorOf(id);
            _expectNonexistent(id);
            guild.activeWeightWad(id);
            _expectNonexistent(id);
            guild.atDidOf(id);
            _expectNonexistent(id);
            guild.tileLabelOf(id);
            _expectNonexistent(id);
            guild.tokenURI(id);
        }
    }

    /// @dev The whole URI, built apart from the contract. Also checks that the JSON parses.
    function _uri(
        string memory number,
        uint8 face,
        string memory cohort,
        string memory letter,
        string memory state,
        string memory extra
    ) internal pure returns (string memory) {
        string memory json = string.concat(
            '{"name":"CASPr Guild Badge #',
            number,
            '","description":"One of 12,000 CASPr Guild Badges: a single exact CASPr hexagon, a collectable its holder can lock as a team badge.","image":"data:image/svg+xml;base64,',
            vm.toBase64(bytes(CasprFaces.svg(face))),
            '","attributes":[{"trait_type":"Cohort","value":"',
            cohort
        );
        json = string.concat(
            json,
            '"},{"trait_type":"Face","value":"',
            letter,
            '"},{"trait_type":"Lock State","value":"',
            state,
            '"}',
            extra,
            "]}"
        );
        assertEq(vm.parseJsonString(json, ".attributes[1].value"), letter);
        return string.concat("data:application/json;base64,", vm.toBase64(bytes(json)));
    }
}
