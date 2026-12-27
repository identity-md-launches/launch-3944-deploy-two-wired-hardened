// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {ScoreboardHook} from "../../src/MasterScoreboardHook.sol";
import {MockRung} from "../../src/mocks/MockRungs.sol";

/// @dev A registered collection that misbehaves later. Membership is permanent, so mints must cope.
contract ShiftySource is MockRung {
    enum Mode {
        Honest,
        ClaimsEveryInterface,
        DropsErc721,
        BurnsAllGas,
        OwnerReverts,
        ReentersOnOwnerOf
    }

    error Broken();

    Mode private mode;
    address private target;
    bytes private payload;

    constructor() ERC721("Shifty", "SHIFT") {}

    function set(Mode mode_, address target_, bytes calldata payload_) external {
        mode = mode_;
        target = target_;
        payload = payload_;
    }

    function supportsInterface(bytes4 id) public view override returns (bool) {
        if (mode == Mode.ClaimsEveryInterface) return true;
        if (mode == Mode.DropsErc721) return id == 0x01ffc9a7;
        if (mode == Mode.BurnsAllGas) {
            assembly ("memory-safe") {
                invalid()
            }
        }
        return super.supportsInterface(id);
    }

    function ownerOf(uint256 id) public view override returns (address) {
        if (mode == Mode.OwnerReverts) revert Broken();
        if (mode == Mode.ReentersOnOwnerOf) {
            // Only a static call can happen here, so a state-changing re-entry has to fail.
            (bool ok,) = target.staticcall{gas: 200_000}(payload);
            if (ok) return address(0);
        }
        return super.ownerOf(id);
    }
}

contract Mover is IERC721Receiver {
    address private immutable sink;
    MockRung private immutable again;

    constructor(address sink_, MockRung again_) {
        sink = sink_;
        again = again_;
    }

    function onERC721Received(address, address, uint256 id, bytes calldata) external returns (bytes4) {
        if (msg.sender == address(again)) again.mint();
        else if (sink != address(0)) IERC721(msg.sender).transferFrom(address(this), sink, id);
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract HostileSourcesTest is ScoreTestBase {
    function test_RegisteredSourceThatTurnsHostileMintsNothingUntilHonestAgain() public {
        ShiftySource source = new ShiftySource();
        hook.registerCollection(address(source), _sign(hook.collectionDigest(address(source))));
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, source, 9);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        hook.attestScore(a, certificate);
        bytes memory invalid = abi.encodeWithSelector(HouseCollections.InvalidCollection.selector, address(source));
        for (uint8 mode = 1; mode <= 4; ++mode) {
            source.set(ShiftySource.Mode(mode), address(0), "");
            bytes memory expected = mode == 4 ? abi.encodeWithSelector(ShiftySource.Broken.selector) : invalid;
            vm.prank(alice);
            vm.expectRevert(expected);
            hook.scoreboardMintWithSig(a, POINTER, certificate);
            vm.prank(alice);
            vm.expectRevert(expected);
            hook.scoreboardMint(a, POINTER);
            assertFalse(hook.nonceUsed(alice, a.nonce));
            assertEq(hook.sourceReceipt(address(source), a.sourceTokenId), 0);
        }
        // A fresh certificate, whose attestation would have to write.
        HouseCollections.ScoreAuthorization memory b = _prepare(bob, sound, 5);
        bytes memory other = _sign(hook.scoreDigest(b));
        source.set(ShiftySource.Mode.ReentersOnOwnerOf, address(hook), abi.encodeCall(hook.attestScore, (b, other)));
        vm.prank(alice);
        assertEq(hook.scoreboardMint(a, POINTER), 1);
        assertFalse(hook.isScoreAttested(b));
        assertEq(hook.totalSupply(), 1);
    }

    function test_RegistrationRefusesContractsThatFakeErc165() public {
        ShiftySource source = new ShiftySource();
        bytes memory certificate = _sign(hook.collectionDigest(address(source)));
        for (uint8 mode = 1; mode <= 3; ++mode) {
            source.set(ShiftySource.Mode(mode), address(0), "");
            vm.expectRevert(abi.encodeWithSelector(HouseCollections.InvalidCollection.selector, address(source)));
            hook.registerCollection(address(source), certificate);
            assertFalse(hook.registeredCollection(address(source)));
        }
        bytes memory zero = _sign(hook.collectionDigest(address(0)));
        vm.expectRevert(abi.encodeWithSelector(HouseCollections.InvalidCollection.selector, address(0)));
        hook.registerCollection(address(0), zero);
        // The scoreboard is an ERC-721 too. Its receipts must never buy more receipts.
        bytes memory self = _sign(hook.collectionDigest(address(hook)));
        vm.expectRevert(abi.encodeWithSelector(HouseCollections.InvalidCollection.selector, address(hook)));
        hook.registerCollection(address(hook), self);
    }

    function test_CertificateKindsAreNotInterchangeable() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 9);
        bytes memory membership = _sign(hook.collectionDigest(address(art)));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.attestScore(a, membership);
        ShiftySource source = new ShiftySource();
        bytes memory score = _sign(hook.scoreDigest(a));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.registerCollection(address(source), score);
    }

    function test_PlayerContractMayPassTheReceiptOnInsideItsCallback() public {
        address player = address(new Mover(bob, sound));
        HouseCollections.ScoreAuthorization memory a = _prepareFromAlice(player);
        assertEq(_mint(a, true), 1);
        assertEq(hook.ownerOf(1), bob);
        assertEq(hook.balanceOf(player), 0);
        // The score belongs to whoever played, not to whoever holds the receipt.
        assertEq(hook.receiptOf(1).player, player);
        assertTrue(hook.isQualifiedTopScorer(player));
        assertFalse(hook.isQualifiedTopScorer(bob));
    }

    function test_MockSourcesStopAtTheirLimitEvenThroughReentry() public {
        this.fill(3499);
        address reentrant = address(new Mover(address(0), art));
        vm.prank(reentrant);
        // The nested mint takes the turn after the last one, and undoes the whole call.
        vm.expectRevert(MockRung.MockSupplyExhausted.selector);
        art.mint();
        assertEq(art.totalSupply(), 3499);
        vm.prank(alice);
        assertEq(art.mint(), 3500);
        vm.prank(alice);
        vm.expectRevert(MockRung.MockSupplyExhausted.selector);
        art.mint();
        assertEq(art.totalSupply(), art.MOCK_SUPPLY_LIMIT());
        vm.prank(alice);
        assertEq(sound.mint(), 1);
        // Both limits together leave the scoreboard room for later house collections.
        assertLt(2 * art.MOCK_SUPPLY_LIMIT(), hook.MAX_SUPPLY());
    }

    function test_MockSourceRefusesAContractThatCannotHoldTokens() public {
        vm.prank(address(guild));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(guild)));
        art.mint();
        assertEq(art.totalSupply(), 0);
    }

    function fill(uint256 count) external {
        vm.startPrank(bob);
        for (uint256 i; i < count; ++i) {
            art.mint();
        }
        vm.stopPrank();
    }

    /// @dev Gives the contract its source by transfer, because its callback would move a fresh mint.
    function _prepareFromAlice(address player) private returns (HouseCollections.ScoreAuthorization memory a) {
        a = _prepare(alice, art, 9);
        vm.prank(alice);
        art.transferFrom(alice, player, a.sourceTokenId);
        a.player = player;
    }
}

contract CertificateTest is ScoreTestBase {
    uint256 private constant CURVE_ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    /// @dev (r, n - s, other v) recovers the same signer, so it must be refused as a second encoding.
    function testFuzz_MalleatedAndCompactFormsAreRefused(uint256 score, uint256 cut) public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, score);
        bytes32 digest = hook.scoreDigest(a);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNING_KEY, digest);
        bytes32 twin = bytes32(CURVE_ORDER - uint256(s));
        assertEq(ecrecover(digest, v == 27 ? 28 : 27, r, twin), hook.collectionAuthority());
        bytes[4] memory bad;
        bad[0] = abi.encodePacked(r, twin, v == 27 ? uint8(28) : uint8(27));
        bad[1] = abi.encodePacked(r, bytes32(uint256(s) | (uint256(v - 27) << 255)));
        bad[2] = abi.encodePacked(r, s, v, uint8(0));
        bad[3] = abi.encodePacked(r, s, v == 27 ? uint8(28) : uint8(27));
        for (uint256 i; i < 4; ++i) {
            vm.expectRevert(HouseCollections.InvalidCertificate.selector);
            hook.attestScore(a, bad[i]);
        }
        bytes memory whole = abi.encodePacked(r, s, v);
        bytes memory part = new bytes(cut % 65);
        for (uint256 i; i < part.length; ++i) {
            part[i] = whole[i];
        }
        vm.prank(alice);
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.scoreboardMintWithSig(a, POINTER, part);
        assertEq(_mint(a, true), 1);
    }

    /// @dev Any other bytes than those signed fail in both flows, down to a single flipped bit.
    /// forge-config: default.fuzz.runs = 512
    function testFuzz_PointerBytesAreBoundExactly(bytes32 seed, uint256 size, uint256 at, uint8 change) public {
        size = bound(size, 1, 256);
        bytes memory signed = new bytes(size);
        for (uint256 i; i < size; ++i) {
            signed[i] = keccak256(abi.encode(seed, i))[0]; // arbitrary bytes, not only valid UTF-8
        }
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 1);
        a.pointerHash = keccak256(signed);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        bytes memory other;
        if (change % 3 == 0 && size > 1) {
            other = new bytes(size - 1);
            for (uint256 i; i < size - 1; ++i) {
                other[i] = signed[i];
            }
        } else if (change % 3 == 1 && size < 256) {
            other = bytes.concat(signed, hex"00");
        } else {
            other = bytes.concat(signed);
            other[at % size] ^= bytes1(uint8(1 << (change % 8)));
        }
        vm.prank(alice);
        vm.expectRevert(ScoreboardHook.PointerHashMismatch.selector);
        hook.scoreboardMintWithSig(a, string(other), certificate);
        hook.attestScore(a, certificate);
        vm.prank(alice);
        vm.expectRevert(ScoreboardHook.PointerHashMismatch.selector);
        hook.scoreboardMint(a, string(other));
        // Swapping the hash along with the bytes needs a certificate of its own.
        a.pointerHash = keccak256(other);
        vm.prank(alice);
        vm.expectRevert(HouseCollections.ScoreNotAttested.selector);
        hook.scoreboardMint(a, string(other));
        vm.prank(alice);
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.scoreboardMintWithSig(a, string(other), certificate);
        a.pointerHash = keccak256(signed);
        vm.prank(alice);
        hook.scoreboardMint(a, string(signed));
        assertEq(bytes(hook.tokenURI(1)), signed);
    }

    /// @dev Attesting one run must not open any neighbouring run in the second transaction.
    function testFuzz_AttestationOpensOnlyTheExactRun(uint8 field, uint256 value) public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 500);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        hook.attestScore(a, certificate);
        bytes32 attested = hook.scoreDigest(a);
        field = uint8(bound(field, 0, 7));
        if (field == 0) a.level = uint8(bound(value, 1, 5));
        else if (field == 1) a.score = value == a.score ? 0 : value;
        else if (field == 2) a.replayHash = keccak256(abi.encode(value));
        else if (field == 3) a.sourceCollection = address(sound);
        else if (field == 4) a.modeId = uint8(bound(value, 1, 8));
        else if (field == 5) a.setId = uint8(bound(value, 1, 42));
        else if (field == 6) a.nonce = value == a.nonce ? value - 1 : value;
        else a.deadline = bound(value, a.deadline + 1, type(uint256).max);
        assertNotEq(hook.scoreDigest(a), attested);
        vm.startPrank(alice);
        vm.expectRevert(HouseCollections.ScoreNotAttested.selector);
        hook.scoreboardMint(a, POINTER);
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.scoreboardMintWithSig(a, POINTER, certificate);
        vm.stopPrank();
        assertEq(hook.totalSupply(), 0);
    }

    /// @dev A watcher who relays the certificate first cannot make the player's single transaction fail.
    function test_FrontRunAttestationDoesNotBlockTheOneTransactionMint() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 500);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        vm.startPrank(bob);
        hook.attestScore(a, certificate);
        vm.expectRevert(ScoreboardHook.NotPlayer.selector);
        hook.scoreboardMintWithSig(a, POINTER, certificate);
        vm.stopPrank();
        vm.prank(alice);
        assertEq(hook.scoreboardMintWithSig(a, POINTER, certificate), 1);
        // The attestation stays on record, but nothing can be minted with it again.
        assertTrue(hook.isScoreAttested(a));
        vm.prank(alice);
        vm.expectRevert(HouseCollections.NonceAlreadyUsed.selector);
        hook.scoreboardMint(a, POINTER);
        vm.expectRevert(HouseCollections.NonceAlreadyUsed.selector);
        hook.attestScore(a, certificate);
        assertEq(hook.totalSupply(), 1);
    }
}
