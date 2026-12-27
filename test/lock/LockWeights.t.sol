// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {LockBase, LockSwitchAnchor} from "./LockBase.sol";

/// @notice activeWeightWad and cohortLockedCount for one, two and many locked badges in each bucket.
contract LockWeightsTest is LockBase {
    uint256 internal constant IMD_BUCKET = 2e16;
    uint256 internal constant CORE_BUCKET = 98e16;

    LockSwitchAnchor internal yes;

    function setUp() public override {
        super.setUp();
        yes = new LockSwitchAnchor(true);
    }

    function _sumWeights(uint256[] memory ids) internal view returns (uint256 sum) {
        for (uint256 i; i < ids.length; ++i) {
            sum += guild.activeWeightWad(ids[i]);
        }
    }

    function test_BucketConstants() public view {
        assertEq(guild.COHORT_CAP(), 3000);
        assertEq(guild.IMD_BUCKET_BPS(), 200);
        assertEq(guild.CORE_BUCKET_BPS(), 9800);
        assertEq(guild.IMD_BUCKET_BPS() + guild.CORE_BUCKET_BPS(), 10_000);
    }

    function test_UnlockedWeighsZeroWhateverElseIsLocked() public {
        uint256 lockedImd = _imd(alice);
        uint256 lockedCore = _proof(alice);
        _lockBadge(alice, lockedImd);
        _lockBadge(alice, lockedCore);
        for (uint8 c; c < 4; ++c) {
            uint256 id = _mint(GuildCaspr12K.Cohort(c), bob);
            assertEq(guild.activeWeightWad(id), 0);
        }
        // And back to zero once unlocked.
        _unlockBadge(alice, lockedImd);
        assertEq(guild.activeWeightWad(lockedImd), 0);
    }

    function test_OneLockedBadgeTakesTheWholeBucket() public {
        uint256 imd = _imd(alice);
        _lockBadge(alice, imd);
        assertEq(guild.activeWeightWad(imd), IMD_BUCKET);
        for (uint8 c = 1; c < 4; ++c) {
            uint256 id = _mint(GuildCaspr12K.Cohort(c), alice);
            _lockBadge(alice, id);
            assertEq(guild.activeWeightWad(id), CORE_BUCKET);
            // Cohort 0 is untouched by the core bucket.
            assertEq(guild.activeWeightWad(imd), IMD_BUCKET);
            _unlockBadge(alice, id);
            assertEq(guild.activeWeightWad(id), 0);
        }
    }

    function test_ExternalLockCarriesWeightToo() public {
        uint256 imd = _imd(alice);
        uint256 core = _bridge(alice);
        _lockExternal(alice, imd, address(yes));
        _lockExternal(alice, core, address(yes));
        assertEq(guild.activeWeightWad(imd), IMD_BUCKET);
        assertEq(guild.activeWeightWad(core), CORE_BUCKET);
        _assertCounts(1, 0, 0, 1);
    }

    function test_TwoLockedBadgesShareTheBucket() public {
        uint256 a = _imd(alice);
        uint256 b = _imd(bob);
        _lockBadge(alice, a);
        _lockExternal(bob, b, address(yes));
        assertEq(guild.activeWeightWad(a), IMD_BUCKET / 2);
        assertEq(guild.activeWeightWad(b), IMD_BUCKET / 2);

        for (uint8 c = 1; c < 4; ++c) {
            uint256 x = _mint(GuildCaspr12K.Cohort(c), alice);
            uint256 y = _mint(GuildCaspr12K.Cohort(c), bob);
            _lockBadge(alice, x);
            _lockBadge(bob, y);
            assertEq(guild.activeWeightWad(x), CORE_BUCKET / 2);
            assertEq(guild.activeWeightWad(y), CORE_BUCKET / 2);
            assertEq(_count(GuildCaspr12K.Cohort(c)), 2);
            _unlockBadge(alice, x);
            _unlockBadge(bob, y);
        }
        // The IMD pair is unaffected.
        assertEq(guild.activeWeightWad(a) + guild.activeWeightWad(b), IMD_BUCKET);
    }

    function test_CoreBucketIsSharedAcrossCohortsOneToThree() public {
        uint256 p = _proof(alice);
        uint256 l = _leader(bob);
        uint256 d = _bridge(carol);
        uint256 imd = _imd(alice);
        _lockBadge(alice, p);
        _lockBadge(bob, l);
        _lockBadge(carol, d);
        _lockBadge(alice, imd);
        _assertCounts(1, 1, 1, 1);
        uint256 third = CORE_BUCKET / 3;
        assertEq(guild.activeWeightWad(p), third);
        assertEq(guild.activeWeightWad(l), third);
        assertEq(guild.activeWeightWad(d), third);
        assertLe(3 * third, CORE_BUCKET);
        assertEq(guild.activeWeightWad(imd), IMD_BUCKET);

        // Self-dilution both ways: an unlock raises the others.
        _unlockBadge(bob, l);
        assertEq(guild.activeWeightWad(p), CORE_BUCKET / 2);
        assertEq(guild.activeWeightWad(d), CORE_BUCKET / 2);
        assertEq(guild.activeWeightWad(l), 0);
    }

    function test_ManyLockedImdBadgesSumToAtMostTwoPercent() public {
        uint256[] memory ids = new uint256[](97);
        for (uint256 i; i < ids.length; ++i) {
            ids[i] = _imd(alice);
            _lockBadge(alice, ids[i]);
            uint256 sum = _sumWeights(_prefix(ids, i + 1));
            assertLe(sum, IMD_BUCKET);
            assertEq(guild.activeWeightWad(ids[i]), IMD_BUCKET / (i + 1));
            // Rounding loses less than one wei per badge.
            assertGt(sum + i + 1, IMD_BUCKET);
        }
        _assertCounts(97, 0, 0, 0);
    }

    function test_ManyLockedCoreBadgesSumToAtMostNinetyEightPercent() public {
        uint256[] memory ids = new uint256[](60);
        for (uint256 i; i < ids.length; ++i) {
            GuildCaspr12K.Cohort cohort = GuildCaspr12K.Cohort(1 + (i % 3));
            ids[i] = _mint(cohort, alice);
            if (i % 2 == 0) _lockBadge(alice, ids[i]);
            else _lockExternal(alice, ids[i], address(yes));
            uint256 sum = _sumWeights(_prefix(ids, i + 1));
            assertLe(sum, CORE_BUCKET);
            assertGt(sum + i + 1, CORE_BUCKET);
        }
        _assertCounts(0, 20, 20, 20);
        // Locked IMD badges add nothing to the core sum, and the two buckets total at most 1e18.
        uint256 imd = _imd(bob);
        _lockBadge(bob, imd);
        assertEq(guild.activeWeightWad(ids[0]), CORE_BUCKET / 60);
        assertLe(_sumWeights(ids) + guild.activeWeightWad(imd), 1e18);
    }

    function test_EveryImdBadgeLockedAtTheCap() public {
        uint256 cap = guild.COHORT_CAP();
        for (uint256 i; i < cap; ++i) {
            _lockBadge(alice, _imd(alice));
        }
        _assertCounts(cap, 0, 0, 0);
        uint256 each = IMD_BUCKET / cap;
        uint256 sum;
        for (uint256 id = 1; id <= cap; ++id) {
            uint256 w = guild.activeWeightWad(id);
            assertEq(w, each);
            sum += w;
        }
        assertLe(sum, IMD_BUCKET);
        assertGt(sum + cap, IMD_BUCKET);
        // Unlocking one gives the rest a larger, still bounded share.
        _unlockBadge(alice, 1);
        assertEq(guild.activeWeightWad(2), IMD_BUCKET / (cap - 1));
        assertLe((cap - 1) * guild.activeWeightWad(2), IMD_BUCKET);
    }

    function testFuzz_BucketSumsStayBounded(uint8 imdCount, uint8 coreCount, uint8 unlockEvery) public {
        imdCount = uint8(bound(imdCount, 0, 30));
        coreCount = uint8(bound(coreCount, 0, 30));
        unlockEvery = uint8(bound(unlockEvery, 2, 5));
        uint256[] memory imds = new uint256[](imdCount);
        uint256[] memory cores = new uint256[](coreCount);
        uint256 lockedImd;
        uint256 lockedCore;
        for (uint256 i; i < imdCount; ++i) {
            imds[i] = _imd(alice);
            if (i % unlockEvery != 0) {
                _lockBadge(alice, imds[i]);
                ++lockedImd;
            }
        }
        for (uint256 i; i < coreCount; ++i) {
            cores[i] = _mint(GuildCaspr12K.Cohort(1 + (i % 3)), alice);
            if (i % unlockEvery != 0) {
                _lockBadge(alice, cores[i]);
                ++lockedCore;
            }
        }
        uint256 imdSum = _sumWeights(imds);
        uint256 coreSum = _sumWeights(cores);
        assertLe(imdSum, IMD_BUCKET);
        assertLe(coreSum, CORE_BUCKET);
        assertEq(_count(GuildCaspr12K.Cohort.IMD_EXCLUSIVE), lockedImd);
        assertEq(
            _count(GuildCaspr12K.Cohort.PROOF_HOUSE) + _count(GuildCaspr12K.Cohort.GAME_LEADERS)
                + _count(GuildCaspr12K.Cohort.ATPROTO_BRIDGE),
            lockedCore
        );
        if (lockedImd > 0) assertGt(imdSum + lockedImd, IMD_BUCKET);
        else assertEq(imdSum, 0);
        if (lockedCore > 0) assertGt(coreSum + lockedCore, CORE_BUCKET);
        else assertEq(coreSum, 0);
    }

    function _prefix(uint256[] memory ids, uint256 n) internal pure returns (uint256[] memory out) {
        out = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            out[i] = ids[i];
        }
    }
}
