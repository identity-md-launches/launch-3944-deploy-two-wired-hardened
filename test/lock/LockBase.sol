// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {QualificationStub} from "../helpers/QualificationStub.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";

/// @dev Answers whatever it was last told. Starts with `answer_`.
contract LockSwitchAnchor is IExternalBadgeAnchor {
    bool public answer;

    constructor(bool answer_) {
        answer = answer_;
    }

    function setAnswer(bool answer_) external {
        answer = answer_;
    }

    function canUnlock(address, uint256, address) external view returns (bool) {
        return answer;
    }
}

/// @dev True only for one exact (collection, tokenId, caller), so a wrong argument is refused.
contract LockExactArgsAnchor is IExternalBadgeAnchor {
    address public collection;
    uint256 public tokenId;
    address public caller;

    function permit(address collection_, uint256 tokenId_, address caller_) external {
        (collection, tokenId, caller) = (collection_, tokenId_, caller_);
    }

    function canUnlock(address collection_, uint256 tokenId_, address caller_) external view returns (bool) {
        return collection_ == collection && tokenId_ == tokenId && caller_ == caller;
    }
}

/// @dev Reverts with a custom error, a string, or nothing, as chosen.
contract LockRevertingAnchor is IExternalBadgeAnchor {
    error AnchorSaysNo(uint256 tokenId);

    uint8 public mode; // 0 custom error, 1 string, 2 empty revert

    function setMode(uint8 mode_) external {
        mode = mode_;
    }

    function canUnlock(address, uint256 tokenId, address) external view returns (bool) {
        if (mode == 0) revert AnchorSaysNo(tokenId);
        if (mode == 1) revert("anchor says no");
        revert();
    }
}

/// @dev Has code but no canUnlock: its fallback returns no data at all.
contract LockSilentAnchor {
    fallback() external {}
}

/// @dev Reads the collection during canUnlock: true while the badge is still EXTERNAL_LOCKED to this
///      anchor and owned by the caller. Proves the views it sees are the pre-unlock state.
contract LockReadingAnchor is IExternalBadgeAnchor {
    function canUnlock(address collection, uint256 tokenId, address caller) external view returns (bool) {
        GuildCaspr12K guild = GuildCaspr12K(collection);
        return guild.ownerOf(tokenId) == caller && guild.locked(tokenId)
            && guild.lockStateOf(tokenId) == GuildCaspr12K.LockState.EXTERNAL_LOCKED
            && guild.externalAnchorOf(tokenId) == address(this);
    }
}

/// @dev Not declared view: it tries to write during canUnlock. `mode` 0 calls back into the
///      collection to unlock again and reverts if that fails; 1 does the same but swallows the
///      failure and answers true; 2 writes its own storage; 3 calls back to lock another badge.
contract LockReentrantAnchor {
    GuildCaspr12K public immutable guild;
    uint8 public mode;
    uint256 public calls;
    uint256 public otherTokenId;

    constructor(GuildCaspr12K guild_) {
        guild = guild_;
    }

    function setMode(uint8 mode_, uint256 otherTokenId_) external {
        mode = mode_;
        otherTokenId = otherTokenId_;
    }

    function canUnlock(address, uint256 tokenId, address) external returns (bool) {
        if (mode == 0) {
            guild.unlockFromExternalBadge(tokenId);
            return true;
        }
        if (mode == 1) {
            (bool ok,) = address(guild).call(abi.encodeCall(GuildCaspr12K.unlockFromExternalBadge, (tokenId)));
            return !ok;
        }
        if (mode == 2) {
            ++calls;
            return true;
        }
        guild.lockAsBadge(otherTokenId);
        return true;
    }
}

abstract contract LockBase is Test {
    GuildCaspr12K internal guild;
    QualificationStub internal hook;

    address internal authority = makeAddr("authority");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal stranger = makeAddr("stranger");

    uint256 internal didCounter;

    function setUp() public virtual {
        hook = new QualificationStub();
        guild = new GuildCaspr12K(address(hook), authority);
    }

    function _imd(address to) internal returns (uint256) {
        vm.prank(authority);
        return guild.mintImdExclusive(to);
    }

    function _proof(address to) internal returns (uint256) {
        vm.prank(to);
        return guild.mintProofHouse();
    }

    function _leader(address to) internal returns (uint256) {
        vm.startPrank(to);
        hook.postMockScore(1);
        uint256 id = guild.mintGameLeader();
        vm.stopPrank();
        return id;
    }

    function _bridge(address to) internal returns (uint256) {
        string memory did = _did(didCounter++);
        vm.prank(to);
        return guild.mintAtprotoBridge(did);
    }

    /// @dev Mint one badge of `cohort` to `to`. GAME_LEADERS uses a fresh wallet and transfers.
    function _mint(GuildCaspr12K.Cohort cohort, address to) internal returns (uint256 id) {
        if (cohort == GuildCaspr12K.Cohort.IMD_EXCLUSIVE) return _imd(to);
        if (cohort == GuildCaspr12K.Cohort.PROOF_HOUSE) return _proof(to);
        if (cohort == GuildCaspr12K.Cohort.ATPROTO_BRIDGE) return _bridge(to);
        address leader = makeAddr(string.concat("leader", vm.toString(guild.totalSupply())));
        id = _leader(leader);
        vm.prank(leader);
        guild.transferFrom(leader, to, id);
    }

    /// @dev "did:plc:" and 24 characters of a-z2-7 that spell `n` in base 32.
    function _did(uint256 n) internal pure returns (string memory) {
        bytes memory alphabet = "abcdefghijklmnopqrstuvwxyz234567";
        bytes memory body = new bytes(24);
        for (uint256 i; i < 24; ++i) {
            body[23 - i] = alphabet[n % 32];
            n /= 32;
        }
        return string.concat("did:plc:", string(body));
    }

    function _lockBadge(address owner, uint256 id) internal {
        vm.prank(owner);
        guild.lockAsBadge(id);
    }

    function _unlockBadge(address owner, uint256 id) internal {
        vm.prank(owner);
        guild.unlockFromBadge(id);
    }

    function _lockExternal(address owner, uint256 id, address anchor) internal {
        vm.prank(owner);
        guild.lockToExternalBadge(id, anchor);
    }

    function _count(GuildCaspr12K.Cohort cohort) internal view returns (uint256) {
        return guild.cohortLockedCount(cohort);
    }

    function _assertCounts(uint256 c0, uint256 c1, uint256 c2, uint256 c3) internal view {
        assertEq(_count(GuildCaspr12K.Cohort.IMD_EXCLUSIVE), c0, "cohortLockedCount(0)");
        assertEq(_count(GuildCaspr12K.Cohort.PROOF_HOUSE), c1, "cohortLockedCount(1)");
        assertEq(_count(GuildCaspr12K.Cohort.GAME_LEADERS), c2, "cohortLockedCount(2)");
        assertEq(_count(GuildCaspr12K.Cohort.ATPROTO_BRIDGE), c3, "cohortLockedCount(3)");
    }

    function _assertState(uint256 id, GuildCaspr12K.LockState state, address anchor) internal view {
        assertEq(uint8(guild.lockStateOf(id)), uint8(state), "lockStateOf");
        assertEq(guild.locked(id), state != GuildCaspr12K.LockState.UNLOCKED, "locked");
        assertEq(guild.externalAnchorOf(id), anchor, "externalAnchorOf");
    }
}
