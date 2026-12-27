// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {IScoreboardHook} from "../../src/interfaces/IScoreboardHook.sol";

contract SelectiveScoreboard is IScoreboardHook {
    address public winner;

    function select(address account) external {
        winner = account;
    }

    function isQualifiedTopScorer(address account) external view returns (bool) {
        return account == winner;
    }
}

abstract contract MintFixture is Test {
    address internal constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address internal alice = makeAddr("Alice");
    address internal bob = makeAddr("Bob");
    address internal carol = makeAddr("Carol");
    QualificationStub internal hook;
    Guild internal guild;

    function setUp() public {
        hook = new QualificationStub();
        guild = new Guild(address(hook), AUTHORITY);
    }

    function proof() internal returns (uint256) {
        vm.prank(alice);
        return guild.mintProofHouse();
    }
}

contract MintSupplyTest is MintFixture {
    // Three base-26 letters after 21 fixed characters give 17,576 distinct PLC suffixes.
    function didFor(uint256 index) internal pure returns (string memory) {
        bytes memory did = bytes("did:plc:aaaaaaaaaaaaaaaaaaaaaaaa");
        for (uint256 i = 32; i > 29; --i) {
            did[i - 1] = bytes1(uint8(97 + index % 26));
            index /= 26;
        }
        return string(did);
    }

    function testAllCohortsReachCapAndRejectNextMint() public {
        assertEq(guild.totalSupply(), 0);
        uint256 faces;
        for (uint8 c; c < 4; ++c) {
            // These are thousands of independent mints sharing one Foundry test gas budget.
            vm.resetGasMetering();
            Guild.Cohort cohort = Guild.Cohort(c);
            assertEq(guild.cohortMinted(cohort), 0);
            for (uint256 start; start < 3000; start += 100) {
                faces |= this.mintBatch(c, start);
            }
            assertEq(guild.cohortMinted(cohort), 3000);
            rejectOverflow(cohort);
            assertEq(guild.totalSupply(), (uint256(c) + 1) * 3000);
        }
        assertEq(faces, 0x1ff);
        assertEq(guild.totalSupply(), 12000);
        for (uint8 c; c < 4; ++c) {
            assertEq(guild.cohortMinted(Guild.Cohort(c)), 3000);
        }
    }

    // A fresh call frame bounds temporary memory for the DID strings and readbacks.
    function mintBatch(uint8 c, uint256 start) external returns (uint256 faces) {
        if (c != 2) vm.startPrank(c == 0 ? AUTHORITY : alice);
        for (uint256 i = start; i < start + 100; ++i) {
            address recipient = alice;
            uint256 id;
            if (c == 0) {
                id = guild.mintImdExclusive(recipient);
            } else if (c == 1) {
                id = guild.mintProofHouse();
            } else if (c == 2) {
                recipient = address(uint160(100000 + i));
                vm.startPrank(recipient);
                hook.postMockScore(i);
                id = guild.mintGameLeader();
                vm.stopPrank();
            } else {
                id = guild.mintAtprotoBridge(didFor(i));
            }
            assertEq(id, uint256(c) * 3000 + i + 1);
            assertEq(guild.ownerOf(id), recipient);
            assertEq(uint8(guild.cohortOf(id)), c);
            uint8 face = guild.casprFaceOf(id);
            assertEq(face, (id - 1) % 9);
            faces |= uint256(1) << face;
        }
        if (c != 2) vm.stopPrank();
    }

    function testCohortAndFaceFollowMixedMintOrder() public {
        assertEq(proof(), 1);
        vm.prank(AUTHORITY);
        assertEq(guild.mintImdExclusive(alice), 2);
        assertEq(proof(), 3);
        assertEq(uint8(guild.cohortOf(1)), 1);
        assertEq(uint8(guild.cohortOf(2)), 0);
        assertEq(uint8(guild.cohortOf(3)), 1);
        assertEq(guild.casprFaceOf(1), 0);
        assertEq(guild.casprFaceOf(2), 1);
        assertEq(guild.casprFaceOf(3), 2);
    }

    function rejectOverflow(Guild.Cohort cohort) internal {
        bytes memory soldOut = abi.encodeWithSelector(Guild.CohortSoldOut.selector, cohort);
        if (cohort == Guild.Cohort.IMD_EXCLUSIVE) {
            vm.prank(AUTHORITY);
            vm.expectRevert(soldOut);
            guild.mintImdExclusive(bob);
        } else if (cohort == Guild.Cohort.PROOF_HOUSE) {
            vm.prank(bob);
            vm.expectRevert(soldOut);
            guild.mintProofHouse();
        } else if (cohort == Guild.Cohort.GAME_LEADERS) {
            vm.startPrank(bob);
            hook.postMockScore(1);
            vm.expectRevert(soldOut);
            guild.mintGameLeader();
            vm.stopPrank();
            assertFalse(guild.hasMintedGameLeader(bob));
        } else {
            string memory fresh = didFor(3000);
            vm.prank(bob);
            vm.expectRevert(soldOut);
            guild.mintAtprotoBridge(fresh);
            assertEq(guild.tokenIdOfDid(fresh), 0);
        }
    }

    function testOnlyAuthorityCanMintExclusiveToNonzeroRecipient() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotAuthority.selector, alice));
        guild.mintImdExclusive(alice);
        vm.startPrank(AUTHORITY);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0)));
        guild.mintImdExclusive(address(0));
        vm.expectEmit(true, true, true, true, address(guild));
        emit IERC721.Transfer(address(0), bob, 1);
        assertEq(guild.mintImdExclusive(bob), 1);
        vm.stopPrank();
        assertEq(guild.ownerOf(1), bob);
        assertEq(guild.cohortMinted(Guild.Cohort.IMD_EXCLUSIVE), 1);
    }

    function testMockQualificationAndLifetimeLimitAfterTransfer() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, alice));
        guild.mintGameLeader();
        hook.postMockScore(0);
        assertEq(guild.mintGameLeader(), 1);
        bytes memory duplicate = abi.encodeWithSelector(Guild.AlreadyMintedGameLeader.selector, alice);
        vm.expectRevert(duplicate);
        guild.mintGameLeader();
        guild.transferFrom(alice, bob, 1);
        hook.postMockScore(1);
        vm.expectRevert(duplicate);
        guild.mintGameLeader();
        vm.stopPrank();
        vm.startPrank(bob);
        hook.postMockScore(1);
        assertEq(guild.mintGameLeader(), 2);
        vm.stopPrank();
        assertEq(guild.balanceOf(bob), 2);
    }

    function testQualificationUsesCurrentCallerAtMint() public {
        SelectiveScoreboard scores = new SelectiveScoreboard();
        Guild gated = new Guild(address(scores), AUTHORITY);
        scores.select(alice);
        scores.select(bob);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, alice));
        gated.mintGameLeader();
        assertFalse(gated.hasMintedGameLeader(alice));
        vm.prank(bob);
        assertEq(gated.mintGameLeader(), 1);
        scores.select(alice);
        vm.prank(alice);
        assertEq(gated.mintGameLeader(), 2);
        assertEq(gated.ownerOf(2), alice);
    }
}

contract MintDidTest is MintFixture {
    string constant A = "did:plc:az27az27az27az27az27az27";
    string constant B = "did:plc:234567234567234567234567";
    string constant C = "did:plc:abcdefghijklmnopqrstuvwx";

    function bridge(string memory did) internal returns (uint256) {
        vm.prank(alice);
        return guild.mintAtprotoBridge(did);
    }

    function testInvalidShapeRejectedByMintAndBindWithoutStateChange() public {
        uint256 id = bridge(A);
        string memory shortDid = "did:plc:abcdefghijklmnopqrstuvw";
        string[9] memory invalid = [
            "",
            shortDid,
            string.concat(A, "a"),
            "did:web:abcdefghijklmnopqrstuvwx",
            "did:plc:Abcdefghijklmnopqrstuvwx",
            string.concat(shortDid, "0"),
            string.concat(shortDid, "1"),
            string.concat(shortDid, "8"),
            string.concat(shortDid, "-")
        ];
        vm.startPrank(alice);
        for (uint256 i; i < invalid.length; ++i) {
            vm.expectRevert(Guild.InvalidDid.selector);
            guild.mintAtprotoBridge(invalid[i]);
            vm.expectRevert(Guild.InvalidDid.selector);
            guild.bindAtDid(id, invalid[i]);
            assertEq(guild.tokenIdOfDid(invalid[i]), 0);
        }
        vm.stopPrank();
        assertEq(guild.totalSupply(), 1);
        assertEq(guild.cohortMinted(Guild.Cohort.ATPROTO_BRIDGE), 1);
        assertEq(guild.atDidOf(id), A);
        assertEq(guild.tokenIdOfDid(A), id);
    }

    function testDidUniqueAcrossWalletsAndRebindFreesOldDid() public {
        uint256 first = bridge(A);
        uint256 second = bridge(B);
        bytes memory taken = abi.encodeWithSelector(Guild.DidInUse.selector, first);
        vm.prank(bob);
        vm.expectRevert(taken);
        guild.mintAtprotoBridge(A);
        vm.startPrank(alice);
        vm.expectRevert(taken);
        guild.bindAtDid(first, A);
        vm.expectRevert(taken);
        guild.bindAtDid(second, A);
        assertEq(guild.tokenIdOfDid(B), second);
        assertEq(guild.atDidOf(second), B);
        guild.bindAtDid(first, C);
        vm.stopPrank();
        assertEq(guild.atDidOf(first), C);
        assertEq(guild.tokenIdOfDid(C), first);
        assertEq(guild.tokenIdOfDid(A), 0);
        vm.prank(bob);
        assertEq(guild.mintAtprotoBridge(A), 3);
        assertEq(guild.tokenIdOfDid(A), 3);
    }

    function testOnlyCurrentOwnerMayRebindEvenWithApproval() public {
        uint256 id = bridge(A);
        rejectBinding(bob, id);
        vm.prank(alice);
        guild.approve(bob, id);
        rejectBinding(bob, id);
        vm.prank(bob);
        guild.transferFrom(alice, bob, id);
        assertEq(guild.atDidOf(id), "");
        assertEq(guild.tokenIdOfDid(A), 0);
        rejectBinding(alice, id);
        vm.startPrank(bob);
        guild.lockAsBadge(id);
        guild.bindAtDid(id, B);
        vm.stopPrank();
        assertEq(guild.tokenIdOfDid(B), id);
        assertEq(guild.atDidOf(id), B);
        assertTrue(guild.locked(id));
    }

    function rejectBinding(address caller, uint256 id) internal {
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotBadgeOwner.selector, id, caller));
        guild.bindAtDid(id, B);
    }

    function testProofOwnerCannotBind() public {
        uint256 id = proof();
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotAtprotoBadge.selector, id));
        guild.bindAtDid(id, A);
        assertEq(guild.tokenIdOfDid(A), 0);
    }
}

contract MintERC721Test is MintFixture {
    function testIdentityConstantsAndInterfaces() public view {
        assertEq(guild.name(), "CASPr Guild Badges");
        assertEq(guild.symbol(), "CASPR");
        assertEq(guild.COHORT_CAP(), 3000);
        assertEq(guild.IMD_BUCKET_BPS(), 200);
        assertEq(guild.CORE_BUCKET_BPS(), 9800);
        assertTrue(guild.supportsInterface(0x01ffc9a7)); // ERC-165
        assertTrue(guild.supportsInterface(0x80ac58cd)); // ERC-721
        assertTrue(guild.supportsInterface(0x5b5e139f)); // Metadata
        assertTrue(guild.supportsInterface(0x49064906));
        assertTrue(guild.supportsInterface(0xb45a3c0e)); // ERC-5192
        assertFalse(guild.supportsInterface(0xffffffff));
        assertFalse(guild.supportsInterface(0));
    }

    function testUnmintedReadsRevertAtZeroAndNextId() public {
        proof();
        for (uint256 id; id <= 2; id += 2) {
            bytes memory missing = abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id);
            vm.expectRevert(missing);
            guild.ownerOf(id);
            vm.expectRevert(missing);
            guild.cohortOf(id);
            vm.expectRevert(missing);
            guild.casprFaceOf(id);
            vm.expectRevert(missing);
            guild.getApproved(id);
        }
    }

    function testApprovalAppliesToOneTokenAndClearsOnTransfer() public {
        uint256 id = proof();
        uint256 other = proof();
        assertFalse(guild.locked(id));
        assertEq(uint8(guild.lockStateOf(id)), 0);
        assertEq(guild.activeWeightWad(id), 0);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidApprover.selector, bob));
        guild.approve(carol, id);
        vm.prank(alice);
        guild.approve(bob, id);
        assertEq(guild.getApproved(id), bob);
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, bob, other));
        guild.transferFrom(alice, carol, other);
        vm.expectEmit(true, true, true, true, address(guild));
        emit IERC721.Transfer(alice, carol, id);
        guild.transferFrom(alice, carol, id);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, bob, id));
        guild.transferFrom(carol, bob, id);
        vm.stopPrank();
        assertEq(guild.ownerOf(id), carol);
        assertEq(guild.getApproved(id), address(0));
        assertEq(guild.balanceOf(alice), 1);
        assertEq(guild.balanceOf(carol), 1);
        assertEq(guild.totalSupply(), 2);
        assertEq(uint8(guild.cohortOf(id)), 1);
        assertEq(guild.casprFaceOf(id), 0);
        assertFalse(guild.locked(id));
    }

    function testOperatorCanSafeTransferUntilRevoked() public {
        uint256 first = proof();
        uint256 second = proof();
        vm.prank(alice);
        guild.setApprovalForAll(bob, true);
        assertTrue(guild.isApprovedForAll(alice, bob));
        vm.prank(bob);
        guild.safeTransferFrom(alice, carol, first, "data");
        assertEq(guild.ownerOf(first), carol);
        vm.prank(alice);
        guild.setApprovalForAll(bob, false);
        assertFalse(guild.isApprovedForAll(alice, bob));
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, bob, second));
        guild.safeTransferFrom(alice, carol, second);
        assertEq(guild.ownerOf(second), alice);
    }

    function testInvalidReceiversRollBackAndOwnerCanStillTransfer() public {
        uint256 id = proof();
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(0)));
        guild.transferFrom(alice, address(0), id);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(hook)));
        guild.safeTransferFrom(alice, address(hook), id);
        assertEq(guild.ownerOf(id), alice);
        assertEq(guild.balanceOf(address(hook)), 0);
        guild.safeTransferFrom(alice, bob, id);
        vm.stopPrank();
        assertEq(guild.ownerOf(id), bob);
    }
}
