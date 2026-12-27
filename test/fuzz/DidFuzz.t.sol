// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";

/// @notice Fuzzes random strings against the DID rule ("did:plc:" followed by 24 characters of
///         a-z2-7) in four modes that each stress a different part of the check, and asserts that
///         `mintAtprotoBridge` accepts a string exactly when an independent model of the rule says it
///         is valid.
contract DidFuzzTest is Test {
    GuildCaspr12K internal guild;
    QualificationStub internal hook;
    address internal authority = makeAddr("authority");
    address internal alice = makeAddr("alice");

    function setUp() public {
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_DidRuleMatchesModel(uint256 modeSeed, uint256 lenSeed, uint256 contentSeed, uint256 corruptSeed)
        public
    {
        uint256 mode = bound(modeSeed, 0, 3);
        bytes memory candidate;

        if (mode == 0) {
            // Fully random length and bytes: mostly exercises the length check.
            uint256 len = bound(lenSeed, 0, 48);
            candidate = _randomBytes(len, contentSeed);
        } else if (mode == 1) {
            // Right length and prefix, random suffix bytes: exercises the charset check.
            candidate = _withPrefix(_randomSuffix(contentSeed));
        } else if (mode == 2) {
            // Right length, valid suffix, prefix corrupted at a random offset: exercises the prefix
            // check in isolation.
            bytes memory suffix = _validSuffix(contentSeed);
            candidate = _withPrefix(suffix);
            uint256 offset = bound(corruptSeed, 0, 7);
            candidate[offset] = bytes1(uint8(candidate[offset]) ^ 0x20);
        } else {
            // Boundary lengths right around 32, otherwise valid.
            uint8[7] memory lens = [0, 1, 7, 8, 31, 32, 33];
            uint256 len = lens[bound(lenSeed, 0, 6)];
            if (len >= 8) {
                bytes memory suffixLen = len > 8 ? _validSuffixOfLength(len - 8, contentSeed) : bytes("");
                candidate = bytes.concat("did:plc:", suffixLen);
            } else {
                candidate = _randomBytes(len, contentSeed);
            }
        }

        bool expectedValid = _isValidDid(candidate);
        string memory did = string(candidate);

        if (expectedValid) {
            vm.prank(alice);
            uint256 tokenId = guild.mintAtprotoBridge(did);
            assertEq(guild.atDidOf(tokenId), did);
            assertEq(guild.tokenIdOfDid(did), tokenId);
        } else {
            vm.expectRevert(GuildCaspr12K.InvalidDid.selector);
            vm.prank(alice);
            guild.mintAtprotoBridge(did);
        }
    }

    /// @dev One byte of a bound DID is replaced, half the time by a neighbour of the allowed ranges.
    ///      Moving the badge there works exactly when the model accepts the text and it is unused,
    ///      and only then frees the old DID.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_OneByteAwayFromValid(uint256 seed, uint256 position, uint256 replacement, bool edge) public {
        bytes memory edges = "`az{1278AZ/:";
        bytes memory candidate = _withPrefix(_validSuffix(seed));
        string memory first = string(bytes.concat(candidate));
        position = bound(position, 0, 31);
        candidate[position] =
            edge ? edges[bound(replacement, 0, edges.length - 1)] : bytes1(uint8(bound(replacement, 0, 255)));
        string memory second = string(candidate);

        vm.prank(alice);
        uint256 id = guild.mintAtprotoBridge(first);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.DidInUse.selector, id));
        guild.mintAtprotoBridge(first);

        bool moves;
        if (!_isValidDid(candidate)) {
            vm.expectRevert(GuildCaspr12K.InvalidDid.selector);
        } else if (keccak256(candidate) == keccak256(bytes(first))) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.DidInUse.selector, id));
        } else {
            moves = true;
        }
        vm.prank(alice);
        guild.bindAtDid(id, second);

        assertEq(guild.atDidOf(id), moves ? second : first);
        assertEq(guild.tokenIdOfDid(first), moves ? 0 : id);
        if (moves) {
            assertEq(guild.tokenIdOfDid(second), id);
            assertEq(guild.mintAtprotoBridge(first), id + 1);
        }
    }

    // Model, independent of the contract --------------------------------------------------------

    function _isValidDid(bytes memory b) internal pure returns (bool) {
        if (b.length != 32) return false;
        bytes memory prefix = "did:plc:";
        for (uint256 i; i < 8; ++i) {
            if (b[i] != prefix[i]) return false;
        }
        for (uint256 i = 8; i < 32; ++i) {
            bytes1 c = b[i];
            bool lower = c >= "a" && c <= "z";
            bool digit = c >= "2" && c <= "7";
            if (!lower && !digit) return false;
        }
        return true;
    }

    // Helpers -------------------------------------------------------------------------------------

    function _randomBytes(uint256 len, uint256 seed) internal pure returns (bytes memory out) {
        out = new bytes(len);
        for (uint256 i; i < len; ++i) {
            out[i] = bytes1(uint8(bound(uint256(keccak256(abi.encode(seed, i))), 0, 255)));
        }
    }

    function _randomSuffix(uint256 seed) internal pure returns (bytes memory) {
        return _randomBytes(24, seed);
    }

    bytes internal constant CHARSET = "abcdefghijklmnopqrstuvwxyz234567";

    function _validSuffix(uint256 seed) internal pure returns (bytes memory) {
        return _validSuffixOfLength(24, seed);
    }

    function _validSuffixOfLength(uint256 len, uint256 seed) internal pure returns (bytes memory out) {
        out = new bytes(len);
        for (uint256 i; i < len; ++i) {
            out[i] = CHARSET[bound(uint256(keccak256(abi.encode(seed, "v", i))), 0, CHARSET.length - 1)];
        }
    }

    function _withPrefix(bytes memory suffix) internal pure returns (bytes memory) {
        return bytes.concat("did:plc:", suffix);
    }
}
