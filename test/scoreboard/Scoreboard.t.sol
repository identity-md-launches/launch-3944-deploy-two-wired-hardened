// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ScoreTestBase, SigningScoreboard} from "../helpers/ScoreTestBase.sol";
import {MasterScoreboardHook, ScoreboardHook} from "../../src/MasterScoreboardHook.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {MasterCountNFT} from "../../src/MasterCountNFT.sol";
import {MockArtRung} from "../../src/mocks/MockRungs.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

contract ScoreboardTest is ScoreTestBase {
    function test_IdentityAuthorityCounterAndInitialSources() public {
        MasterScoreboardHook deployed = new MasterScoreboardHook(address(art), address(sound));
        assertEq(deployed.name(), "Master Scoreboard Counter");
        assertEq(deployed.symbol(), "MCOUNT");
        assertEq(deployed.MAX_SUPPLY(), 100_000);
        assertEq(deployed.collectionAuthority(), AUTHORITY);
        assertEq(MasterCountNFT(address(deployed.masterNFT())).scoreboard(), address(deployed));
        assertEq(deployed.totalSupply(), 0);
        assertTrue(deployed.registeredCollection(address(art)));
        assertTrue(deployed.registeredCollection(address(sound)));
        assertTrue(deployed.supportsInterface(0x80ac58cd));
        assertTrue(deployed.supportsInterface(0x5b5e139f));
        assertFalse(deployed.supportsInterface(0xffffffff));
    }

    function testFuzz_OneAndTwoTransactionPathsRecordEverything(uint256 score, uint8 mode, uint8 set, bool oneTx)
        public
    {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, score);
        a.modeId = uint8(bound(mode, 1, 9));
        a.setId = uint8(bound(set, 1, 43));
        uint256 id = _mint(a, oneTx);
        assertEq(id, 1);
        assertEq(hook.ownerOf(id), alice);
        assertEq(art.ownerOf(a.sourceTokenId), alice);
        assertEq(hook.totalSupply(), 1);
        assertEq(hook.masterNFT().masterCount(), 1);
        assertEq(hook.replayReceipt(a.replayHash), id);
        assertEq(hook.sourceReceipt(address(art), a.sourceTokenId), id);
        assertTrue(hook.nonceUsed(alice, a.nonce));
        assertTrue(hook.isScoreAttested(a));
        assertEq(hook.tokenURI(id), POINTER);
        ScoreboardHook.Receipt memory receipt = hook.receiptOf(id);
        assertEq(receipt.player, alice);
        assertEq(receipt.level, a.level);
        assertEq(receipt.score, score);
        assertEq(receipt.modeId, a.modeId);
        assertEq(receipt.setId, a.setId);
        assertEq(receipt.replayHash, a.replayHash);
        assertEq(receipt.pointer, POINTER);
        assertEq(receipt.sourceCollection, address(art));
        assertEq(receipt.sourceTokenId, a.sourceTokenId);
        assertEq(hook.bestScore(alice), score);
        assertEq(hook.bestReceiptId(alice), 1);
        assertTrue(hook.isQualifiedTopScorer(alice));
    }

    function test_TwoTransactionRelayIsIdempotentAndCannotStealMint() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 100);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        vm.prank(bob);
        hook.attestScore(a, certificate);
        hook.attestScore(a, certificate);
        assertFalse(hook.nonceUsed(alice, a.nonce));
        assertEq(hook.totalSupply(), 0);
        vm.prank(bob);
        vm.expectRevert(ScoreboardHook.NotPlayer.selector);
        hook.scoreboardMint(a, POINTER);
        vm.prank(alice);
        assertEq(hook.scoreboardMint(a, POINTER), 1);
    }

    function test_PointerSubstitutionFailsInBothFlowsWithoutConsumingAnything() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 100);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        hook.attestScore(a, certificate);
        vm.startPrank(alice);
        vm.expectRevert(ScoreboardHook.PointerHashMismatch.selector);
        hook.scoreboardMint(a, "ipfs://substituted");
        vm.expectRevert(ScoreboardHook.PointerHashMismatch.selector);
        hook.scoreboardMintWithSig(a, "ipfs://substituted", certificate);
        vm.stopPrank();
        assertFalse(hook.nonceUsed(alice, a.nonce));
        assertEq(hook.totalSupply(), 0);
        assertEq(_mint(a, true), 1);
    }

    function test_DigestMatchesIndependentEip712Encoding() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 765);
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "VerifiedScore(address player,uint8 level,uint256 score,bytes32 replayHash,bytes32 pointerHash,address sourceCollection,uint256 sourceTokenId,uint8 modeId,uint8 setId,uint256 nonce,uint256 deadline)"
                ),
                a.player,
                a.level,
                a.score,
                a.replayHash,
                keccak256(bytes(POINTER)),
                a.sourceCollection,
                a.sourceTokenId,
                a.modeId,
                a.setId,
                a.nonce,
                a.deadline
            )
        );
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Master Scoreboard Counter"),
                keccak256("2"),
                uint256(11_155_111),
                address(hook)
            )
        );
        assertEq(hook.scoreDigest(a), keccak256(abi.encodePacked(hex"1901", domain, structHash)));
    }

    function test_AllSignedFieldsAreBound() public {
        HouseCollections.ScoreAuthorization memory original = _prepare(alice, art, 500);
        bytes memory certificate = _sign(hook.scoreDigest(original));
        for (uint256 field; field < 11; ++field) {
            HouseCollections.ScoreAuthorization memory a =
                abi.decode(abi.encode(original), (HouseCollections.ScoreAuthorization));
            if (field == 0) a.player = bob;
            else if (field == 1) a.level = 1;
            else if (field == 2) a.score++;
            else if (field == 3) a.replayHash = keccak256("other run");
            else if (field == 4) a.pointerHash = keccak256("other pointer");
            else if (field == 5) a.sourceCollection = address(sound);
            else if (field == 6) a.sourceTokenId++;
            else if (field == 7) a.modeId = 1;
            else if (field == 8) a.setId = 1;
            else if (field == 9) a.nonce++;
            else a.deadline++;
            vm.expectRevert(HouseCollections.InvalidCertificate.selector);
            hook.attestScore(a, certificate);
            assertFalse(hook.isScoreAttested(a));
        }
        assertEq(_mint(original, true), 1);
    }

    function test_ChainAndHookDomainsPreventReplayIncludingStoredAttestation() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        hook.attestScore(a, certificate);
        SigningScoreboard second = new SigningScoreboard(vm.addr(SIGNING_KEY), address(art), address(sound));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        second.attestScore(a, certificate);
        vm.chainId(1);
        assertFalse(hook.isScoreAttested(a));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.attestScore(a, certificate);
        vm.prank(alice);
        vm.expectRevert(HouseCollections.ScoreNotAttested.selector);
        hook.scoreboardMint(a, POINTER);
        vm.chainId(11_155_111);
        vm.prank(alice);
        hook.scoreboardMint(a, POINTER);
    }

    function test_ExpiredCertificateAndExpiredPendingAttestationBothFail() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        hook.attestScore(a, certificate);
        vm.warp(a.deadline + 1);
        vm.expectRevert(HouseCollections.SignatureExpired.selector);
        hook.attestScore(a, certificate);
        vm.startPrank(alice);
        vm.expectRevert(HouseCollections.SignatureExpired.selector);
        hook.scoreboardMint(a, POINTER);
        vm.expectRevert(HouseCollections.SignatureExpired.selector);
        hook.scoreboardMintWithSig(a, POINTER, certificate);
        vm.stopPrank();
        assertFalse(hook.nonceUsed(alice, a.nonce));
    }

    function test_DeadlineIsInclusive() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        vm.warp(a.deadline);
        assertEq(_mint(a, true), 1);
    }

    function test_UnattestedAndWrongAuthorityCannotMint() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        vm.prank(alice);
        vm.expectRevert(HouseCollections.ScoreNotAttested.selector);
        hook.scoreboardMint(a, POINTER);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(123, hook.scoreDigest(a));
        vm.prank(alice);
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.scoreboardMintWithSig(a, POINTER, abi.encodePacked(r, s, v));
        assertEq(hook.totalSupply(), 0);
    }

    function test_MalformedNonCanonicalSignaturesAreRejected() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        bytes32 digest = hook.scoreDigest(a);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNING_KEY, digest);
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.attestScore(a, "");
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.attestScore(a, abi.encodePacked(r, s, uint8(0)));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.attestScore(a, abi.encodePacked(r, bytes32(type(uint256).max), v));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.attestScore(a, abi.encodePacked(bytes32(0), bytes32(0), uint8(27)));
    }

    function test_NonceAndReplayAndSourceAreIndependentlySingleUse() public {
        HouseCollections.ScoreAuthorization memory first = _prepare(alice, art, 50);
        HouseCollections.ScoreAuthorization memory next = _prepare(alice, sound, 60);
        _mint(first, true);
        next.nonce = first.nonce;
        bytes memory nonceCertificate = _sign(hook.scoreDigest(next));
        vm.expectRevert(HouseCollections.NonceAlreadyUsed.selector);
        hook.attestScore(next, nonceCertificate);
        next.nonce = 900;
        next.replayHash = first.replayHash;
        bytes memory cert = _sign(hook.scoreDigest(next));
        vm.prank(alice);
        vm.expectRevert(ScoreboardHook.ReplayAlreadyUsed.selector);
        hook.scoreboardMintWithSig(next, POINTER, cert);
        next.replayHash = keccak256("unused replay");
        next.sourceCollection = first.sourceCollection;
        next.sourceTokenId = first.sourceTokenId;
        cert = _sign(hook.scoreDigest(next));
        vm.prank(alice);
        vm.expectRevert(ScoreboardHook.SourceAlreadyRedeemed.selector);
        hook.scoreboardMintWithSig(next, POINTER, cert);
        assertFalse(hook.nonceUsed(alice, 900));
        assertEq(hook.totalSupply(), 1);
    }

    function test_NoncesAreUnorderedAndScopedToPlayer() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 50);
        HouseCollections.ScoreAuthorization memory b = _prepare(bob, sound, 60);
        a.nonce = 100;
        b.nonce = 100;
        _mint(a, true);
        _mint(b, false);
        a = _prepare(alice, art, 70);
        a.nonce = 0;
        _mint(a, true);
        assertEq(hook.totalSupply(), 3);
    }

    function test_ApprovalDoesNotAllowSourceRedemptionAndOwnershipIsRechecked() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 50);
        a.player = bob;
        hook.attestScore(a, _sign(hook.scoreDigest(a)));
        vm.prank(alice);
        art.approve(bob, a.sourceTokenId);
        vm.prank(bob);
        vm.expectRevert(HouseCollections.NotSourceOwner.selector);
        hook.scoreboardMint(a, POINTER);
        vm.prank(bob);
        art.transferFrom(alice, bob, a.sourceTokenId);
        vm.prank(bob);
        assertEq(hook.scoreboardMint(a, POINTER), 1);
    }

    function test_ReceiptTransfersDoNotTransferScoreOrAllowSourceReuse() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 50);
        uint256 id = _mint(a, true);
        vm.startPrank(alice);
        hook.safeTransferFrom(alice, bob, id);
        art.transferFrom(alice, bob, a.sourceTokenId);
        vm.stopPrank();
        assertTrue(hook.isQualifiedTopScorer(alice));
        assertFalse(hook.isQualifiedTopScorer(bob));
        assertEq(hook.receiptOf(id).player, alice);
        assertEq(hook.tokenURI(id), POINTER);
        a.player = bob;
        a.replayHash = keccak256("other replay");
        bytes memory certificate = _sign(hook.scoreDigest(a));
        vm.prank(bob);
        vm.expectRevert(ScoreboardHook.SourceAlreadyRedeemed.selector);
        hook.scoreboardMintWithSig(a, POINTER, certificate);
    }

    function testFuzz_InputBounds(uint8 level, uint8 mode, uint8 set, uint16 size) public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        a.level = level;
        a.modeId = mode;
        a.setId = set;
        string memory pointer = string(new bytes(bound(size, 0, 300)));
        a.pointerHash = keccak256(bytes(pointer));
        bytes memory certificate = _sign(hook.scoreDigest(a));
        vm.prank(alice);
        bool valid;
        if (level == 0 || level > 6) {
            vm.expectRevert(HouseCollections.InvalidLevel.selector);
        } else if (mode == 0 || mode > 9) {
            vm.expectRevert(HouseCollections.InvalidModeId.selector);
        } else if (set == 0 || set > 43) {
            vm.expectRevert(HouseCollections.InvalidSetId.selector);
        } else if (bytes(pointer).length == 0 || bytes(pointer).length > 256) {
            vm.expectRevert(ScoreboardHook.InvalidPointerLength.selector);
        } else {
            valid = true;
        }
        hook.scoreboardMintWithSig(a, pointer, certificate);
        assertEq(hook.totalSupply(), valid ? 1 : 0);
    }

    function test_EmptyReplayInvalidPlayerAndUtf8PointerByteLimit() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        a.player = address(0);
        vm.expectRevert(HouseCollections.InvalidPlayer.selector);
        hook.attestScore(a, "");
        a.player = alice;
        bytes32 replay = a.replayHash;
        a.replayHash = bytes32(0);
        vm.expectRevert(HouseCollections.EmptyReplayHash.selector);
        hook.attestScore(a, "");
        a.replayHash = replay;
        string memory pointer = string.concat(string(new bytes(254)), unicode"ñ");
        a.pointerHash = keccak256(bytes(pointer));
        bytes memory certificate = _sign(hook.scoreDigest(a));
        vm.prank(alice);
        hook.scoreboardMintWithSig(a, pointer, certificate);
        assertEq(bytes(hook.tokenURI(1)).length, 256);
    }

    function test_CounterIsOnlyForItsHookAndStopsAt100000() public {
        MasterCountNFT counter = MasterCountNFT(address(hook.masterNFT()));
        vm.prank(AUTHORITY);
        vm.expectRevert(MasterCountNFT.OnlyScoreboard.selector);
        counter.incrementCount();
        // Exercise the counter's real transition to the cap; no storage-slot assumptions.
        vm.startPrank(address(hook));
        for (uint256 i; i < 99_999; ++i) {
            counter.incrementCount();
        }
        vm.stopPrank();
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 4);
        assertEq(_mint(a, true), 100_000);
        HouseCollections.ScoreAuthorization memory b = _prepare(bob, sound, 5);
        bytes memory certificate = _sign(hook.scoreDigest(b));
        vm.prank(bob);
        vm.expectRevert(MasterCountNFT.SupplyExhausted.selector);
        hook.scoreboardMintWithSig(b, POINTER, certificate);
        assertFalse(hook.nonceUsed(bob, b.nonce));
        assertFalse(hook.isScoreAttested(b));
        assertEq(hook.totalSupply(), 100_000);
    }

    function test_CollectionRegistrationRequiresAuthorityAndValidERC721() public {
        MockArtRung third = new MockArtRung();
        bytes memory certificate = _sign(hook.collectionDigest(address(third)));
        vm.prank(bob);
        hook.registerCollection(address(third), certificate);
        assertTrue(hook.registeredCollection(address(third)));
        vm.expectRevert(abi.encodeWithSelector(HouseCollections.AlreadyRegistered.selector, address(third)));
        hook.registerCollection(address(third), certificate);
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.registerCollection(address(this), certificate);
        bytes memory eoaCertificate = _sign(hook.collectionDigest(alice));
        vm.expectRevert(abi.encodeWithSelector(HouseCollections.InvalidCollection.selector, alice));
        hook.registerCollection(alice, eoaCertificate);
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, third, 2);
        _mint(a, true);
    }

    function test_UnregisteredOrNonexistentSourceCannotMint() public {
        MockArtRung third = new MockArtRung();
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, third, 2);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(HouseCollections.UnregisteredCollection.selector, address(third)));
        hook.scoreboardMintWithSig(a, POINTER, certificate);
        a.sourceCollection = address(art);
        certificate = _sign(hook.scoreDigest(a));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, a.sourceTokenId));
        hook.scoreboardMintWithSig(a, POINTER, certificate);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        hook.receiptOf(1);
    }

    function test_NoEthAcceptedAndLegacyUnsignedPointerSelectorIsAbsent() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 5);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        vm.deal(alice, 10);
        vm.startPrank(alice);
        (bool mintOk,) =
            address(hook).call{value: 1}(abi.encodeCall(hook.scoreboardMintWithSig, (a, POINTER, certificate)));
        (bool hookOk,) = address(hook).call{value: 1}("");
        (bool counterOk,) = address(hook.masterNFT()).call{value: 1}("");
        (bool legacyOk,) = address(hook)
            .call(
                abi.encodeWithSignature(
                    "scoreboardMint(uint8,uint256,bytes32,string,address,uint256)",
                    1,
                    5,
                    a.replayHash,
                    POINTER,
                    address(art),
                    a.sourceTokenId
                )
            );
        vm.stopPrank();
        assertFalse(mintOk || hookOk || counterOk || legacyOk);
        assertEq(hook.totalSupply(), 0);
        assertEq(alice.balance, 10);
        assertEq(_mint(a, true), 1);
    }
}
