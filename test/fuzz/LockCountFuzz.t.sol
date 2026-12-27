// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {FuzzAnchor} from "./FuzzAnchor.sol";

/// @notice Fuzzes random sequences of both locks, both unlocks and transfers, by the owner and by
///         others, over badges of all four cohorts. After every step each cohort's
///         `cohortLockedCount` must equal its locked badges counted one by one.
contract LockCountFuzzTest is Test {
    uint256 internal constant N = 8;
    uint256 internal constant STEPS = 32;

    GuildCaspr12K internal guild;
    FuzzAnchor internal anchor;
    address internal authority = makeAddr("authority");
    address[4] internal wallets;
    uint256[N] internal ids;

    // The model.
    address[N] internal owner;
    GuildCaspr12K.LockState[N] internal state;

    /// @dev Two badges of each cohort: badge `i` is of cohort `i % 4`.
    function setUp() public {
        QualificationStub hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
        anchor = new FuzzAnchor();
        wallets = [makeAddr("w0"), makeAddr("w1"), makeAddr("w2"), makeAddr("w3")];
        for (uint256 i; i < N; ++i) {
            address to = wallets[(i + i / 4) % 4];
            owner[i] = to;
            if (i % 4 == 0) {
                vm.prank(authority);
                ids[i] = guild.mintImdExclusive(to);
                continue;
            }
            vm.startPrank(to);
            if (i % 4 == 1) {
                ids[i] = guild.mintProofHouse();
            } else if (i % 4 == 2) {
                hook.postMockScore(1);
                ids[i] = guild.mintGameLeader();
            } else {
                ids[i] = guild.mintAtprotoBridge(
                    i < 4 ? "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa" : "did:plc:bbbbbbbbbbbbbbbbbbbbbbbb"
                );
            }
            vm.stopPrank();
        }
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_CohortLockedCountMatchesLockedTokens(uint256 seed) public {
        for (uint256 step; step < STEPS; ++step) {
            uint256 idx = _pick(seed, step, "idx", N - 1);
            uint256 action = _pick(seed, step, "action", 4);
            // One call in four comes from any wallet, which may or may not be the owner.
            address caller = _pick(seed, step, "stray", 3) == 0 ? wallets[_pick(seed, step, "caller", 3)] : owner[idx];

            if (action == 0) {
                _lock(idx, caller, GuildCaspr12K.LockState.HOLDER_BADGE);
            } else if (action == 1) {
                _lock(idx, caller, GuildCaspr12K.LockState.EXTERNAL_LOCKED);
            } else if (action == 2) {
                _unlock(idx, caller, GuildCaspr12K.LockState.HOLDER_BADGE);
            } else if (action == 3) {
                anchor.setAllowed(_pick(seed, step, "allowed", 2) != 0);
                _unlock(idx, caller, GuildCaspr12K.LockState.EXTERNAL_LOCKED);
            } else {
                _transfer(idx, caller, wallets[_pick(seed, step, "to", 3)]);
            }
            _checkAgainstModel();
        }
    }

    // Steps ---------------------------------------------------------------------------------------

    function _lock(uint256 idx, address caller, GuildCaspr12K.LockState kind) internal {
        uint256 id = ids[idx];
        bool ok;
        if (caller != owner[idx]) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, caller));
        } else if (state[idx] != GuildCaspr12K.LockState.UNLOCKED) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        } else {
            ok = true;
        }
        vm.prank(caller);
        if (kind == GuildCaspr12K.LockState.HOLDER_BADGE) guild.lockAsBadge(id);
        else guild.lockToExternalBadge(id, address(anchor));
        if (ok) state[idx] = kind;
    }

    function _unlock(uint256 idx, address caller, GuildCaspr12K.LockState kind) internal {
        uint256 id = ids[idx];
        bool ok;
        if (caller != owner[idx]) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotBadgeOwner.selector, id, caller));
        } else if (state[idx] != kind) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.WrongLockState.selector, id, state[idx]));
        } else if (kind == GuildCaspr12K.LockState.EXTERNAL_LOCKED && !anchor.allowed()) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.AnchorRefusedUnlock.selector, id, address(anchor)));
        } else {
            ok = true;
        }
        vm.prank(caller);
        if (kind == GuildCaspr12K.LockState.HOLDER_BADGE) guild.unlockFromBadge(id);
        else guild.unlockFromExternalBadge(id);
        if (ok) state[idx] = GuildCaspr12K.LockState.UNLOCKED;
    }

    /// @dev Locked badges are refused before the caller is looked at.
    function _transfer(uint256 idx, address caller, address to) internal {
        uint256 id = ids[idx];
        bool ok;
        if (state[idx] != GuildCaspr12K.LockState.UNLOCKED) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, id));
        } else if (caller != owner[idx]) {
            vm.expectRevert(abi.encodeWithSignature("ERC721InsufficientApproval(address,uint256)", caller, id));
        } else {
            ok = true;
        }
        vm.prank(caller);
        guild.transferFrom(owner[idx], to, id);
        if (ok) owner[idx] = to;
    }

    // Model ---------------------------------------------------------------------------------------

    function _checkAgainstModel() internal view {
        uint256[4] memory counted;
        for (uint256 i; i < N; ++i) {
            bool isLocked = state[i] != GuildCaspr12K.LockState.UNLOCKED;
            if (isLocked) ++counted[i % 4];
            assertEq(guild.ownerOf(ids[i]), owner[i]);
            assertEq(uint8(guild.lockStateOf(ids[i])), uint8(state[i]));
            assertEq(guild.locked(ids[i]), isLocked);
        }
        for (uint256 c; c < 4; ++c) {
            assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort(c)), counted[c]);
        }
    }

    function _pick(uint256 seed, uint256 step, string memory what, uint256 max) internal pure returns (uint256) {
        return bound(uint256(keccak256(abi.encode(seed, step, what))), 0, max);
    }
}
