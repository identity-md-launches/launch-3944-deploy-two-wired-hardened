// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdStorage, stdStorage} from "forge-std/StdStorage.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";

/// @notice Fuzzes random interleavings of the four mint entry points around each cohort's cap, and
///         checks that no cohort is ever minted past {GuildCaspr12K.COHORT_CAP} and that cohorts never
///         borrow from one another's cap.
contract MintCapsFuzzTest is Test {
    using stdStorage for StdStorage;

    bytes internal constant ALPHABET = "abcdefghijklmnopqrstuvwxyz234567";

    GuildCaspr12K internal guild;
    QualificationStub internal hook;
    address internal authority = makeAddr("authority");

    function setUp() public {
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
    }

    /// @dev Sets each cohort's `cohortMinted` to `COHORT_CAP - remaining` via storage, then fires a
    ///      random-order sequence of mint attempts across all four cohorts. Every attempt is checked
    ///      against a local model of remaining capacity: it must succeed while capacity remains and
    ///      revert `CohortSoldOut` the moment it runs out, regardless of how the four cohorts are
    ///      interleaved or how many extra attempts follow the cap.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_MintNeverExceedsCohortCap(
        uint256 orderSeed,
        uint8 remIMD,
        uint8 remProof,
        uint8 remLeader,
        uint8 remBridge,
        uint8 extraAttempts
    ) public {
        uint256[4] memory remaining;
        remaining[0] = bound(remIMD, 0, 5);
        remaining[1] = bound(remProof, 0, 5);
        remaining[2] = bound(remLeader, 0, 5);
        remaining[3] = bound(remBridge, 0, 5);
        uint256 extra = bound(extraAttempts, 0, 8);

        uint256 cap = guild.COHORT_CAP();
        for (uint256 c; c < 4; ++c) {
            _setCohortMinted(uint8(c), cap - remaining[c]);
        }

        uint256 totalAttempts = remaining[0] + remaining[1] + remaining[2] + remaining[3] + extra;
        for (uint256 i; i < totalAttempts; ++i) {
            uint8 cohort = uint8(uint256(keccak256(abi.encode(orderSeed, i))) % 4);
            _qualifyIfGameLeader(cohort, i);
            if (remaining[cohort] > 0) {
                uint256 beforeMinted = guild.cohortMinted(GuildCaspr12K.Cohort(cohort));
                _mintCohort(cohort, i);
                remaining[cohort] -= 1;
                assertEq(guild.cohortMinted(GuildCaspr12K.Cohort(cohort)), beforeMinted + 1);
            } else {
                vm.expectRevert(
                    abi.encodeWithSelector(GuildCaspr12K.CohortSoldOut.selector, GuildCaspr12K.Cohort(cohort))
                );
                _mintCohort(cohort, i);
            }
            assertLe(guild.cohortMinted(GuildCaspr12K.Cohort(cohort)), cap);
        }

        for (uint256 c; c < 4; ++c) {
            assertEq(guild.cohortMinted(GuildCaspr12K.Cohort(c)), cap - remaining[c]);
        }
    }

    /// @dev From an empty collection, a random order of the four mints with refused calls mixed in:
    ///      ids run 1, 2, 3... and every badge has the cohort, owner and face its mint gave it.
    /// forge-config: default.fuzz.runs = 512
    function testFuzz_MintOrderKeepsIdsAndCounts(uint256 orderSeed, uint256 steps) public {
        steps = bound(steps, 1, 30);
        uint256[4] memory minted;
        uint256 supply;
        for (uint256 i; i < steps; ++i) {
            uint8 cohort = uint8(bound(uint256(keccak256(abi.encode(orderSeed, i))), 0, 3));
            _refusedMints(i);
            _qualifyIfGameLeader(cohort, i);
            uint256 tokenId = _mintCohort(cohort, i);
            ++minted[cohort];
            assertEq(tokenId, ++supply);
            assertEq(guild.totalSupply(), supply);
            assertEq(guild.ownerOf(tokenId), _addr(i));
            assertEq(uint8(guild.cohortOf(tokenId)), cohort);
            assertEq(guild.casprFaceOf(tokenId), (tokenId - 1) % 9);
            assertFalse(guild.locked(tokenId));
            if (cohort == 2) {
                vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AlreadyMintedGameLeader.selector, _addr(i)));
                vm.prank(_addr(i));
                guild.mintGameLeader();
            }
            for (uint256 c; c < 4; ++c) {
                assertEq(guild.cohortMinted(GuildCaspr12K.Cohort(c)), minted[c]);
            }
        }
    }

    // Helpers -------------------------------------------------------------------------------------

    /// @dev Neither the wrong authority nor an unqualified wallet can mint.
    function _refusedMints(uint256 i) internal {
        address stranger = _addr(i);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotAuthority.selector, stranger));
        vm.prank(stranger);
        guild.mintImdExclusive(stranger);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotQualified.selector, stranger));
        vm.prank(stranger);
        guild.mintGameLeader();
    }

    function _setCohortMinted(uint8 cohort, uint256 value) internal {
        uint256 slot = stdstore.target(address(guild)).sig("cohortMinted(uint8)").with_key(cohort).find();
        vm.store(address(guild), bytes32(slot), bytes32(value));
    }

    function _mintCohort(uint8 cohort, uint256 i) internal returns (uint256) {
        if (cohort == 0) {
            vm.prank(authority);
            return guild.mintImdExclusive(_addr(i));
        }
        if (cohort == 1) {
            address proofTo = _addr(i);
            vm.prank(proofTo);
            return guild.mintProofHouse();
        }
        if (cohort == 2) {
            vm.prank(_addr(i));
            return guild.mintGameLeader();
        }
        address bridgeTo = _addr(i);
        vm.prank(bridgeTo);
        return guild.mintAtprotoBridge(_did(i));
    }

    /// @dev Qualifies the GAME_LEADERS caller for this attempt before the mint call, so a later
    ///      `vm.expectRevert` wraps only the call that must revert on a full cohort.
    function _qualifyIfGameLeader(uint8 cohort, uint256 i) internal {
        if (cohort != 2) return;
        vm.prank(_addr(i));
        hook.postMockScore(1);
    }

    function _addr(uint256 i) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode("mint-caps-addr", i)))));
    }

    /// @dev A valid, unique `did:plc:` DID for small `i` (the fuzzed attempt counts stay well under
    ///      the 32-symbol alphabet's range, so encoding `i` into the last character is enough).
    function _did(uint256 i) internal pure returns (string memory) {
        bytes memory suffix = new bytes(24);
        for (uint256 j; j < 23; ++j) {
            suffix[j] = "a";
        }
        suffix[23] = ALPHABET[i % 32];
        return string.concat("did:plc:", string(suffix));
    }
}
