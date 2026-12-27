// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdStorage, stdStorage} from "forge-std/StdStorage.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {FuzzAnchor} from "./FuzzAnchor.sol";

/// @notice Fuzzes random-sized sets of locked badges and checks that each weight bucket's locked
///         badges never sum past their basis-point cap, and that floor-rounding never loses more than
///         one wei per locked badge of the bucket.
contract WeightBucketsFuzzTest is Test {
    using stdStorage for StdStorage;

    bytes internal constant ALPHABET = "abcdefghijklmnopqrstuvwxyz234567";

    GuildCaspr12K internal guild;
    QualificationStub internal hook;
    address internal authority = makeAddr("authority");

    function setUp() public {
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
    }

    /// @dev Locks a random number of IMD_EXCLUSIVE badges (cohort 0's own bucket) and checks the sum
    ///      of their {activeWeightWad} against {IMD_BUCKET_BPS}.
    /// forge-config: default.fuzz.runs = 512
    function testFuzz_ImdBucketNeverExceedsCap(uint8 countSeed) public {
        uint256 n = bound(countSeed, 1, 24);
        uint256[] memory ids = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            vm.prank(authority);
            ids[i] = guild.mintImdExclusive(_addr(i));
            vm.prank(_addr(i));
            guild.lockAsBadge(ids[i]);
        }

        uint256 bucketWad = guild.IMD_BUCKET_BPS() * 1e14;
        uint256 sum;
        for (uint256 i; i < n; ++i) {
            sum += guild.activeWeightWad(ids[i]);
        }

        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.IMD_EXCLUSIVE), n);
        assertLe(sum, bucketWad);
        assertLt(bucketWad - sum, n);
    }

    /// @dev Locks random-sized sets of PROOF_HOUSE, GAME_LEADERS and ATPROTO_BRIDGE badges (the shared
    ///      core bucket) and checks the sum of their {activeWeightWad} against {CORE_BUCKET_BPS}.
    /// forge-config: default.fuzz.runs = 512
    function testFuzz_CoreBucketNeverExceedsCap(uint8 proofSeed, uint8 leaderSeed, uint8 bridgeSeed) public {
        uint256 nProof = bound(proofSeed, 0, 16);
        uint256 nLeader = bound(leaderSeed, 0, 16);
        uint256 nBridge = bound(bridgeSeed, 0, 16);
        if (nProof + nLeader + nBridge == 0) nProof = 1;

        uint256[] memory ids = new uint256[](nProof + nLeader + nBridge);
        uint256 k;
        for (uint256 i; i < nProof; ++i) {
            address to = _addr(1000 + i);
            vm.prank(to);
            ids[k] = guild.mintProofHouse();
            vm.prank(to);
            guild.lockAsBadge(ids[k]);
            ++k;
        }
        for (uint256 i; i < nLeader; ++i) {
            address to = _addr(2000 + i);
            vm.startPrank(to);
            hook.postMockScore(1);
            ids[k] = guild.mintGameLeader();
            guild.lockAsBadge(ids[k]);
            vm.stopPrank();
            ++k;
        }
        for (uint256 i; i < nBridge; ++i) {
            address to = _addr(3000 + i);
            vm.startPrank(to);
            ids[k] = guild.mintAtprotoBridge(_did(i));
            guild.lockAsBadge(ids[k]);
            vm.stopPrank();
            ++k;
        }

        uint256 n = ids.length;
        uint256 bucketWad = guild.CORE_BUCKET_BPS() * 1e14;
        uint256 sum;
        for (uint256 i; i < n; ++i) {
            sum += guild.activeWeightWad(ids[i]);
        }

        uint256 lockedCore = guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE)
            + guild.cohortLockedCount(GuildCaspr12K.Cohort.GAME_LEADERS)
            + guild.cohortLockedCount(GuildCaspr12K.Cohort.ATPROTO_BRIDGE);
        assertEq(lockedCore, n);
        assertLe(sum, bucketWad);
        assertLt(bucketWad - sum, n);
    }

    /// @dev A random set of 24 badges, six a cohort, is locked: each badge is left alone, locked by its
    ///      holder, locked to an anchor, or locked and unlocked again. Unlocked badges weigh nothing,
    ///      and the locked ones alone fill the two buckets to within a wei each.
    /// forge-config: default.fuzz.runs = 512
    function testFuzz_RandomLockedSetFillsBothBuckets(uint256 seed) public {
        address anchor = address(new FuzzAnchor());
        uint256[4] memory lockedCount;
        bool[25] memory isLocked;
        for (uint256 i; i < 24; ++i) {
            uint256 id = _mint(i % 4, i);
            uint256 fate = bound(uint256(keccak256(abi.encode(seed, i))), 0, 3);
            vm.startPrank(_addr(i));
            if (fate == 1) guild.lockToExternalBadge(id, anchor);
            else if (fate > 1) guild.lockAsBadge(id);
            if (fate == 3) guild.unlockFromBadge(id);
            vm.stopPrank();
            if (fate == 1 || fate == 2) {
                isLocked[id] = true;
                ++lockedCount[i % 4];
            }
        }

        uint256 imdSum;
        uint256 coreSum;
        for (uint256 id = 1; id <= 24; ++id) {
            uint256 weight = guild.activeWeightWad(id);
            assertEq(weight != 0, isLocked[id]);
            if ((id - 1) % 4 == 0) imdSum += weight;
            else coreSum += weight;
        }
        _checkBucket(imdSum, 2e16, lockedCount[0]);
        _checkBucket(coreSum, 98e16, lockedCount[1] + lockedCount[2] + lockedCount[3]);
    }

    /// @dev Any locked counts up to the cap of 3,000 a cohort, set in storage. All locked badges of a
    ///      bucket weigh the same, so its sum is one weight times its count.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_BucketsHoldForAnyLockedCounts(uint256 imd, uint256 proof, uint256 leader, uint256 bridge) public {
        uint256[4] memory counts =
            [bound(imd, 1, 3000), bound(proof, 1, 3000), bound(leader, 1, 3000), bound(bridge, 1, 3000)];
        uint256[4] memory weights;
        for (uint256 c; c < 4; ++c) {
            uint256 id = _mint(c, c);
            vm.prank(_addr(c));
            guild.lockAsBadge(id);
            uint256 slot = stdstore.target(address(guild)).sig("cohortLockedCount(uint8)").with_key(c).find();
            vm.store(address(guild), bytes32(slot), bytes32(counts[c]));
        }
        for (uint256 c; c < 4; ++c) {
            weights[c] = guild.activeWeightWad(c + 1);
        }
        assertEq(weights[1], weights[2]);
        assertEq(weights[1], weights[3]);
        _checkBucket(weights[0] * counts[0], 2e16, counts[0]);
        uint256 core = counts[1] + counts[2] + counts[3];
        _checkBucket(weights[1] * core, 98e16, core);
    }

    // Helpers -------------------------------------------------------------------------------------

    function _checkBucket(uint256 sum, uint256 bucket, uint256 n) internal pure {
        assertLe(sum, bucket);
        if (n == 0) assertEq(sum, 0);
        else assertLt(bucket - sum, n);
    }

    function _mint(uint256 cohort, uint256 i) internal returns (uint256 id) {
        if (cohort == 0) {
            vm.prank(authority);
            return guild.mintImdExclusive(_addr(i));
        }
        vm.startPrank(_addr(i));
        if (cohort == 1) {
            id = guild.mintProofHouse();
        } else if (cohort == 2) {
            hook.postMockScore(1);
            id = guild.mintGameLeader();
        } else {
            id = guild.mintAtprotoBridge(_did(i));
        }
        vm.stopPrank();
    }

    function _addr(uint256 i) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode("weight-bucket-addr", i)))));
    }

    function _did(uint256 i) internal pure returns (string memory) {
        bytes memory suffix = new bytes(24);
        for (uint256 j; j < 23; ++j) {
            suffix[j] = "a";
        }
        suffix[23] = ALPHABET[i % 32];
        return string.concat("did:plc:", string(suffix));
    }
}
