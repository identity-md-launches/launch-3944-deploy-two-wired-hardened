// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {MockRung} from "../../src/mocks/MockRungs.sol";

contract GuildScoreIntegrationTest is ScoreTestBase {
    function test_GameLeaderRequiresMintedVerifiedScoreAndIsOncePerPlayer() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 100);
        hook.attestScore(a, _sign(hook.scoreDigest(a)));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, alice));
        guild.mintGameLeader();
        vm.prank(alice);
        hook.scoreboardMint(a, POINTER);
        vm.prank(alice);
        uint256 badge = guild.mintGameLeader();
        assertEq(uint8(guild.cohortOf(badge)), uint8(Guild.Cohort.GAME_LEADERS));
        vm.prank(alice);
        guild.transferFrom(alice, bob, badge);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.AlreadyMintedGameLeader.selector, alice));
        guild.mintGameLeader();
        vm.prank(alice);
        hook.transferFrom(alice, bob, 1);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, bob));
        guild.mintGameLeader();
        assertEq(guild.totalSupply(), 1);
    }

    function testFuzz_HighestPersonalBestAcrossAllLevelsModesAndSets(uint256[6] memory scores) public {
        uint256 best;
        uint256 firstBest;
        for (uint8 i; i < 6; ++i) {
            HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, scores[i]);
            a.level = i + 1;
            a.modeId = i + 1;
            a.setId = i + 30;
            uint256 id = _mint(a, i % 2 == 0);
            if (i == 0 || scores[i] > best) {
                best = scores[i];
                firstBest = id;
            }
            assertEq(hook.bestScore(alice), best);
            assertEq(hook.bestReceiptId(alice), firstBest);
            assertEq(hook.qualifiedCount(), 1);
            assertEq(hook.leaderAt(1), alice);
            assertEq(hook.totalSupply(), i + 1);
        }
    }
}

contract QualificationBoundaryTest is ScoreTestBase {
    address private early;
    address private late;

    function setUp() public override {
        super.setUp();
        early = makeAddr("early zero");
        late = makeAddr("late zero");
        this.fillBoard();
    }

    function fillBoard() external {
        for (uint256 i; i < 2998; ++i) {
            _play(address(uint160(0x10000 + i)), 10);
        }
        _play(early, 0);
        _play(late, 0);
        assertEq(hook.qualifiedCount(), 3000);
        assertEq(hook.leaderAt(1), late);
        assertEq(hook.liveCutoff(), 0);
    }

    function _play(address player, uint256 score) private returns (uint256) {
        MockRung source = serial % 2 == 0 ? MockRung(art) : MockRung(sound);
        return _mint(_prepare(player, source, score), serial % 2 == 0);
    }

    function test_TieBreakDisplacementAndReentryAffectTheRealGuildGate() public {
        // Earlier verified zero scores qualify while there are vacancies.
        vm.prank(early);
        uint256 badge = guild.mintGameLeader();
        _play(alice, 0);
        assertFalse(hook.isQualifiedTopScorer(alice));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, alice));
        guild.mintGameLeader();
        _play(alice, 1);
        assertFalse(hook.isQualifiedTopScorer(late));
        vm.prank(late);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, late));
        guild.mintGameLeader();
        assertTrue(hook.isQualifiedTopScorer(early));
        _play(early, 1);
        // Alice reached 1 first, so early now loses a tie.
        assertEq(hook.leaderAt(1), early);
        _play(late, 1);
        assertFalse(hook.isQualifiedTopScorer(late));
        _play(late, 2);
        assertTrue(hook.isQualifiedTopScorer(late));
        assertFalse(hook.isQualifiedTopScorer(early));
        assertEq(guild.ownerOf(badge), early);
        vm.prank(late);
        guild.mintGameLeader();
        assertEq(hook.qualifiedCount(), 3000);
        assertEq(hook.liveCutoff(), 1);
    }

    function testFuzz_CutoffMatchesIndependentlySortedPersonalBests(uint256[10] memory scores) public {
        uint256[] memory best = new uint256[](3005);
        for (uint256 i; i < 2998; ++i) {
            best[i] = 10;
        }
        for (uint256 i; i < scores.length; ++i) {
            uint256 index = 3000 + i % 5;
            address player = address(uint160(0x50000 + index));
            uint256 score = i % 4 == 3 ? scores[i] : bound(scores[i], 0, 12);
            _play(player, score);
            if (score > best[index]) best[index] = score;
            uint256[] memory sorted = vm.sort(best);
            assertEq(hook.liveCutoff(), sorted[5]);
            assertEq(hook.qualifiedCount(), 3000);
            assertEq(hook.bestScore(player), best[index]);
        }
    }
}
