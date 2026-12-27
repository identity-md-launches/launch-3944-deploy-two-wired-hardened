// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {IERC4906} from "../../src/interfaces/IERC4906.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";
import {CasprFaces} from "../../src/lib/CasprFaces.sol";

/// @dev An anchor whose answer the test sets.
contract UriTestAnchor is IExternalBadgeAnchor {
    bool internal open;

    function setOpen(bool open_) external {
        open = open_;
    }

    function canUnlock(address, uint256, address) external view returns (bool) {
        return open;
    }
}

/// @dev Strict RFC 4648 base64 decoding, without assembly. Reverts on any character outside the
///      alphabet, on a length that is not a multiple of 4 and on padding anywhere but the end.
library UriBase64 {
    error BadBase64(uint256 index);

    function decode(string memory text) internal pure returns (bytes memory out) {
        bytes memory data = bytes(text);
        uint256 length = data.length;
        if (length % 4 != 0) revert BadBase64(length);
        if (length == 0) return out;
        uint256 pad = data[length - 1] == "=" ? (data[length - 2] == "=" ? 2 : 1) : 0;
        out = new bytes(length / 4 * 3 - pad);
        uint256 j;
        for (uint256 i; i < length; i += 4) {
            bool last = i + 4 == length;
            uint256 n = (_value(data[i], i, false) << 18) | (_value(data[i + 1], i + 1, false) << 12)
                | (_value(data[i + 2], i + 2, last && pad == 2) << 6) | _value(data[i + 3], i + 3, last && pad >= 1);
            out[j++] = bytes1(uint8(n >> 16));
            if (j < out.length) out[j++] = bytes1(uint8(n >> 8));
            if (j < out.length) out[j++] = bytes1(uint8(n));
        }
    }

    function _value(bytes1 char, uint256 index, bool padHere) private pure returns (uint256) {
        if (padHere) {
            if (char != "=") revert BadBase64(index);
            return 0;
        }
        uint8 c = uint8(char);
        if (c >= 65 && c <= 90) return c - 65;
        if (c >= 97 && c <= 122) return c - 71;
        if (c >= 48 && c <= 57) return c + 4;
        if (c == 43) return 62;
        if (c == 47) return 63;
        revert BadBase64(index);
    }
}

/// @notice tokenURI of GuildCaspr12K: format, image, exact tuples, attributes, reverts, ERC-4906
///         events and the gas bound.
contract TokenURITest is Test {
    string internal constant FIXTURE = "test/fixtures/CASPr.shape.json";
    bytes32 internal constant FIXTURE_SHA256 = 0x39255b810b98a6aeeefaf98e51615009606ddd8eaf4fb006da6aa4370b0d38c6;
    string internal constant JSON_PREFIX = "data:application/json;base64,";
    string internal constant SVG_PREFIX = "data:image/svg+xml;base64,";
    uint256 internal constant GAS_BOUND = 16_770_000;

    GuildCaspr12K internal guild;
    QualificationStub internal hook;
    UriTestAnchor internal anchor;
    address internal authority = makeAddr("authority");
    address internal stranger = makeAddr("stranger");

    string internal fixture;
    string[9] internal names = ["Gamma", "Delta", "Theta", "Lambda", "Xi", "Pi", "Sigma", "Phi", "Psi"];
    string[4] internal cohortNames = ["IMD_EXCLUSIVE", "PROOF_HOUSE", "GAME_LEADERS", "ATPROTO_BRIDGE"];
    string[3] internal stateNames = ["UNLOCKED", "HOLDER_BADGE", "EXTERNAL_LOCKED"];

    /// @dev Owner of each of the 36 badges minted in setUp: ids 1-9 cohort 0, 10-18 cohort 1,
    ///      19-27 cohort 2, 28-36 cohort 3. Each block of nine covers the nine faces.
    mapping(uint256 tokenId => address owner) internal ownerOf;

    function setUp() public {
        fixture = vm.readFile(FIXTURE);
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
        anchor = new UriTestAnchor();

        for (uint256 cohort; cohort < 4; ++cohort) {
            for (uint256 k; k < 9; ++k) {
                address owner = makeAddr(string.concat("holder-", Strings.toString(cohort), "-", Strings.toString(k)));
                uint256 id = _mint(cohort, owner, k);
                assertEq(id, cohort * 9 + k + 1);
                ownerOf[id] = owner;
            }
        }
    }

    // Helpers -------------------------------------------------------------------------------------

    function _did(uint256 k) internal pure returns (string memory) {
        bytes memory tail = bytes("abcdefghijklmnopqrstuvwx");
        tail[0] = bytes1(uint8(97 + k));
        return string.concat("did:plc:", string(tail));
    }

    function _mint(uint256 cohort, address owner, uint256 k) internal returns (uint256 id) {
        if (cohort == 0) {
            vm.prank(authority);
            return guild.mintImdExclusive(owner);
        }
        vm.startPrank(owner);
        if (cohort == 1) {
            id = guild.mintProofHouse();
        } else if (cohort == 2) {
            hook.postMockScore(100 + k);
            id = guild.mintGameLeader();
        } else {
            id = guild.mintAtprotoBridge(_did(k));
        }
        vm.stopPrank();
    }

    function _startsWith(bytes memory data, string memory prefix) internal pure returns (bool) {
        bytes memory p = bytes(prefix);
        if (data.length < p.length) return false;
        for (uint256 i; i < p.length; ++i) {
            if (data[i] != p[i]) return false;
        }
        return true;
    }

    function _slice(bytes memory data, uint256 start, uint256 end) internal pure returns (string memory) {
        bytes memory out = new bytes(end - start);
        for (uint256 i; i < out.length; ++i) {
            out[i] = data[start + i];
        }
        return string(out);
    }

    /// @dev Index of the first `needle` at or after `from`, or type(uint256).max.
    function _indexOf(bytes memory data, string memory needle, uint256 from) internal pure returns (uint256) {
        bytes memory n = bytes(needle);
        if (data.length < n.length) return type(uint256).max;
        for (uint256 i = from; i + n.length <= data.length; ++i) {
            bool hit = true;
            for (uint256 j; j < n.length; ++j) {
                if (data[i + j] != n[j]) {
                    hit = false;
                    break;
                }
            }
            if (hit) return i;
        }
        return type(uint256).max;
    }

    /// @dev Strips the prefix, decodes strictly, and checks the base64 is the canonical encoding.
    function _decodeAfter(string memory uri, string memory prefix) internal pure returns (string memory) {
        bytes memory raw = bytes(uri);
        assertTrue(_startsWith(raw, prefix), "prefix");
        string memory body = _slice(raw, bytes(prefix).length, raw.length);
        bytes memory decoded = UriBase64.decode(body);
        assertEq(vm.toBase64(decoded), body, "canonical base64");
        return string(decoded);
    }

    /// @dev The fixture's six tuples of `face` as "a,b,c,d;a,b,c,d;...", built from the file alone.
    function _fixtureTuples(uint8 face) internal view returns (string memory out) {
        string[][] memory points =
            abi.decode(vm.parseJson(fixture, string.concat(".faces.", names[face], ".points")), (string[][]));
        assertEq(points.length, 6, "six vertices");
        for (uint256 i; i < points.length; ++i) {
            assertEq(points[i].length, 4, "4-tuple");
            for (uint256 j; j < 4; ++j) {
                out = string.concat(out, j != 0 ? "," : i == 0 ? "" : ";", points[i][j]);
            }
        }
    }

    /// @dev The value of the single-quoted attribute `name` in `svg`.
    function _svgAttribute(string memory svg, string memory name) internal pure returns (string memory) {
        bytes memory raw = bytes(svg);
        string memory open = string.concat(" ", name, "='");
        uint256 start = _indexOf(raw, open, 0);
        assertTrue(start != type(uint256).max, string.concat("svg attribute ", name));
        start += bytes(open).length;
        assertEq(_indexOf(raw, open, start), type(uint256).max, "attribute appears once");
        uint256 end = _indexOf(raw, "'", start);
        return _slice(raw, start, end);
    }

    function _attr(string memory json, uint256 i, string memory trait) internal pure returns (string memory) {
        string memory path = string.concat(".attributes[", Strings.toString(i), "]");
        assertEq(vm.parseJsonString(json, string.concat(path, ".trait_type")), trait, "trait_type");
        return vm.parseJsonString(json, string.concat(path, ".value"));
    }

    /// @dev Everything the URI of `id` must say, checked against the views and the fixture.
    function _checkUri(uint256 id) internal view returns (string memory json) {
        json = _decodeAfter(guild.tokenURI(id), JSON_PREFIX);

        // Valid JSON with exactly the four top-level keys.
        assertEq(vm.parseJsonKeys(json, "$").length, 4, "top-level keys");
        assertEq(vm.parseJsonString(json, ".name"), string.concat("CASPr Guild Badge #", Strings.toString(id)));
        assertGt(bytes(vm.parseJsonString(json, ".description")).length, 0, "description");

        uint8 face = guild.casprFaceOf(id);
        assertLt(face, 9, "face range");
        assertEq(face, uint8((id - 1) % 9), "face order");

        // The image is a base64 SVG equal to CasprFaces.svg(face), carrying the fixture's tuples.
        string memory svg = _decodeAfter(vm.parseJsonString(json, ".image"), SVG_PREFIX);
        assertEq(svg, CasprFaces.svg(face), "svg");
        assertTrue(_startsWith(bytes(svg), "<svg xmlns='http://www.w3.org/2000/svg'"), "svg root");
        assertEq(_svgAttribute(svg, "data-tuples"), _fixtureTuples(face), "exact tuples");
        assertTrue(
            _indexOf(bytes(svg), string.concat("<title>CASPr ", names[face], "</title>"), 0) != type(uint256).max,
            "title"
        );

        // Attributes agree with the views.
        assertEq(_attr(json, 0, "Cohort"), cohortNames[uint8(guild.cohortOf(id))], "cohort");
        assertEq(_attr(json, 1, "Face"), names[face], "face name");
        assertEq(_attr(json, 2, "Lock State"), stateNames[uint8(guild.lockStateOf(id))], "lock state");
        assertEq(
            guild.locked(id), keccak256(bytes(_attr(json, 2, "Lock State"))) != keccak256("UNLOCKED"), "locked view"
        );

        uint256 next = 3;
        string memory did = guild.atDidOf(id);
        if (bytes(did).length != 0) {
            assertEq(_attr(json, next++, "AT DID"), did, "did");
        }
        bytes32 label = guild.tileLabelOf(id);
        if (label != 0) {
            assertEq(_attr(json, next++, "Tile Label"), Strings.toHexString(uint256(label), 32), "label");
        }
        assertFalse(vm.keyExistsJson(json, string.concat(".attributes[", Strings.toString(next), "]")), "extra attr");
    }

    function _checkAll(GuildCaspr12K.LockState expected) internal view {
        for (uint256 id = 1; id <= 36; ++id) {
            assertEq(uint8(guild.lockStateOf(id)), uint8(expected));
            _checkUri(id);
        }
    }

    // Format, image and attributes ------------------------------------------------------------------

    function test_FixtureIsTheAgreedFile() public view {
        assertEq(sha256(bytes(fixture)), FIXTURE_SHA256);
        assertEq(vm.parseJsonKeys(fixture, ".faces").length, 9);
    }

    function test_EveryFaceAndCohort_Unlocked() public view {
        for (uint256 id = 1; id <= 36; ++id) {
            assertEq(uint8(guild.cohortOf(id)), uint8((id - 1) / 9), "cohort of id");
        }
        _checkAll(GuildCaspr12K.LockState.UNLOCKED);
    }

    function test_EveryFaceAndCohort_HolderBadge() public {
        for (uint256 id = 1; id <= 36; ++id) {
            vm.prank(ownerOf[id]);
            guild.lockAsBadge(id);
        }
        _checkAll(GuildCaspr12K.LockState.HOLDER_BADGE);
    }

    function test_EveryFaceAndCohort_ExternalLocked() public {
        for (uint256 id = 1; id <= 36; ++id) {
            vm.prank(ownerOf[id]);
            guild.lockToExternalBadge(id, address(anchor));
        }
        _checkAll(GuildCaspr12K.LockState.EXTERNAL_LOCKED);
    }

    function test_BackToUnlockedAfterBothUnlocks() public {
        anchor.setOpen(true);
        for (uint256 id = 1; id <= 36; ++id) {
            vm.startPrank(ownerOf[id]);
            if (id % 2 == 0) {
                guild.lockAsBadge(id);
                guild.unlockFromBadge(id);
            } else {
                guild.lockToExternalBadge(id, address(anchor));
                guild.unlockFromExternalBadge(id);
            }
            vm.stopPrank();
        }
        _checkAll(GuildCaspr12K.LockState.UNLOCKED);
    }

    function test_LabelAndDidAppear_AllStates() public {
        bytes32 label = keccak256("tile");
        for (uint256 id = 28; id <= 36; ++id) {
            vm.prank(ownerOf[id]);
            guild.setSwornTileLabel(id, label);
            string memory json = _checkUri(id);
            assertEq(_attr(json, 3, "AT DID"), _did(id - 28));
            assertEq(_attr(json, 4, "Tile Label"), Strings.toHexString(uint256(label), 32));
        }
        for (uint256 id = 28; id <= 36; ++id) {
            vm.prank(ownerOf[id]);
            if (id % 2 == 0) guild.lockAsBadge(id);
            else guild.lockToExternalBadge(id, address(anchor));
            _checkUri(id);
        }
    }

    function testFuzz_LabelShownExactly(bytes32 label, uint8 pick) public {
        uint256 id = uint256(pick) % 36 + 1;
        vm.prank(ownerOf[id]);
        guild.setSwornTileLabel(id, label);
        string memory json = _checkUri(id);
        bool hasDid = id >= 28;
        uint256 at = hasDid ? 4 : 3;
        if (label == 0) {
            assertFalse(vm.keyExistsJson(json, string.concat(".attributes[", Strings.toString(at), "]")));
        } else {
            assertEq(_attr(json, at, "Tile Label"), Strings.toHexString(uint256(label), 32));
        }
    }

    function test_UriIsTheSameOnTwoCalls() public view {
        for (uint256 id = 1; id <= 9; ++id) {
            assertEq(guild.tokenURI(id), guild.tokenURI(id));
        }
    }

    function test_TransferChangesNothingShown() public {
        string memory before = guild.tokenURI(11);
        vm.prank(ownerOf[11]);
        guild.transferFrom(ownerOf[11], stranger, 11);
        assertEq(guild.tokenURI(11), before);
    }

    function test_LastIdOfAFullCohort() public {
        for (uint256 i = guild.cohortMinted(GuildCaspr12K.Cohort.PROOF_HOUSE); i < guild.COHORT_CAP(); ++i) {
            vm.prank(stranger);
            guild.mintProofHouse();
        }
        uint256 last = guild.totalSupply();
        assertEq(last, 36 + 3000 - 9);
        _checkUri(last);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, last + 1));
        guild.tokenURI(last + 1);
    }

    // Unknown tokens ------------------------------------------------------------------------------

    function test_UnknownTokenReverts() public {
        uint256[4] memory ids = [uint256(0), 37, 12_001, type(uint256).max];
        for (uint256 i; i < ids.length; ++i) {
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, ids[i]));
            guild.tokenURI(ids[i]);
        }
    }

    function test_UnknownTokenRevertsOnAFreshCollection() public {
        GuildCaspr12K fresh = new GuildCaspr12K(address(hook), authority);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 1));
        fresh.tokenURI(1);
    }

    function testFuzz_UnknownTokenReverts(uint256 id) public {
        vm.assume(id == 0 || id > 36);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, id));
        guild.tokenURI(id);
    }

    // ERC-4906 ------------------------------------------------------------------------------------

    function _expectUpdate(uint256 id) internal {
        vm.expectEmit(address(guild));
        emit IERC4906.MetadataUpdate(id);
    }

    function test_MetadataUpdateOnEachChangeShown() public {
        uint256 id = 30;
        address owner = ownerOf[id];
        string memory last = guild.tokenURI(id);
        vm.startPrank(owner);

        _expectUpdate(id);
        guild.lockAsBadge(id);
        last = _assertChanged(id, last);

        _expectUpdate(id);
        guild.unlockFromBadge(id);
        last = _assertChanged(id, last);

        _expectUpdate(id);
        guild.lockToExternalBadge(id, address(anchor));
        last = _assertChanged(id, last);

        anchor.setOpen(true);
        _expectUpdate(id);
        guild.unlockFromExternalBadge(id);
        last = _assertChanged(id, last);

        _expectUpdate(id);
        guild.bindAtDid(id, "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz");
        last = _assertChanged(id, last);
        assertEq(_attr(_checkUri(id), 3, "AT DID"), "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz");

        _expectUpdate(id);
        guild.setSwornTileLabel(id, bytes32(uint256(1)));
        last = _assertChanged(id, last);

        _expectUpdate(id);
        guild.setSwornTileLabel(id, bytes32(type(uint256).max));
        last = _assertChanged(id, last);

        _expectUpdate(id);
        guild.setSwornTileLabel(id, 0);
        last = _assertChanged(id, last);
        vm.stopPrank();
    }

    function _assertChanged(uint256 id, string memory previous) internal view returns (string memory now_) {
        now_ = guild.tokenURI(id);
        assertNotEq(now_, previous, "the change shows in the URI");
        _checkUri(id);
    }

    /// @dev Each change of a label or lock on one badge names only that badge.
    function test_MetadataUpdateNamesOnlyTheChangedBadge() public {
        vm.recordLogs();
        vm.prank(ownerOf[5]);
        guild.lockAsBadge(5);
        vm.prank(ownerOf[6]);
        guild.setSwornTileLabel(6, bytes32(uint256(7)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 updates;
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IERC4906.BatchMetadataUpdate.selector, "no batch update");
            if (logs[i].topics[0] == IERC4906.MetadataUpdate.selector) {
                uint256 named = abi.decode(logs[i].data, (uint256));
                assertEq(named, updates == 0 ? 5 : 6);
                ++updates;
            }
        }
        assertEq(updates, 2);
    }

    /// @dev Failed changes show nothing and emit nothing.
    function test_NoUpdateWhenTheChangeReverts() public {
        string memory before = guild.tokenURI(2);
        vm.recordLogs();
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, 2, stranger));
        guild.lockAsBadge(2);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, 2, stranger));
        guild.setSwornTileLabel(2, bytes32(uint256(1)));
        vm.startPrank(ownerOf[2]);
        guild.lockAsBadge(2);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, 2));
        guild.lockAsBadge(2);
        vm.stopPrank();
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 updates;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == IERC4906.MetadataUpdate.selector) ++updates;
        }
        assertEq(updates, 1, "only the successful lock");
        assertNotEq(guild.tokenURI(2), before);
    }

    // Gas -----------------------------------------------------------------------------------------

    function test_EachFaceUnderTheGasBound() public {
        for (uint256 id = 28; id <= 36; ++id) {
            uint256 start = gasleft();
            guild.tokenURI(id);
            assertLt(start - gasleft(), GAS_BOUND, "plain badge with DID");

            vm.startPrank(ownerOf[id]);
            guild.setSwornTileLabel(id, bytes32(type(uint256).max));
            guild.lockToExternalBadge(id, address(anchor));
            vm.stopPrank();
            start = gasleft();
            guild.tokenURI(id);
            assertLt(start - gasleft(), GAS_BOUND, "badge with every attribute");
        }
        for (uint256 id = 1; id <= 9; ++id) {
            uint256 start = gasleft();
            guild.tokenURI(id);
            assertLt(start - gasleft(), GAS_BOUND, "plain badge");
        }
    }
}
