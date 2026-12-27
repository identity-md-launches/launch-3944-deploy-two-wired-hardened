// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";

contract SwitchAnchor is IExternalBadgeAnchor {
    bool public willing;

    function toggle() external {
        willing = !willing;
    }

    function canUnlock(address, uint256, address) external view returns (bool) {
        return willing;
    }
}

/// @notice Random mints, locks, DIDs, transfers, votes, cancellations, time jumps and recoveries by
///         five wallets that are also each other's guardians and destinations.
/// @dev Every call is predicted from a journal kept here: it must succeed, or revert with exactly
///      the predicted error. The model holds what README.md promises, not what storage says.
contract RecoveryHandler is Test {
    struct BadgeModel {
        address owner;
        uint8 cohort;
        uint8 lockState;
        uint8 did; // 0 none, else 1-based index
        bytes32 label;
        address approved;
    }

    struct WalletModel {
        address[3] guardians;
        uint256 epoch;
        address destination;
        uint256 scheduledAt;
        uint256 supplyWhenScheduled;
    }

    uint256 public constant ACTORS = 5;
    uint256 private constant DIDS = 6;
    address private constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    Guild private immutable guild;
    SwitchAnchor private immutable anchor;
    BadgeModel[] private badges;
    uint256[7] private boundTo;
    mapping(address => WalletModel) private wallets;
    mapping(address => mapping(address => address)) private votes;
    mapping(address => mapping(address => uint256)) private votedAt;
    uint256 private clock;

    // Reached outcomes, so a test can show the sequences are not vacuous.
    uint256 public recoveredBadges;
    uint256 public recoveredWhileLocked;
    uint256 public refusedEarly;
    uint256 public refusedExpired;
    uint256 public refusedAfterSnapshot;
    uint256 public expiredResets;
    uint256 public repeatedAfterLapse;
    uint256 public missedByLapse;

    constructor(Guild guild_) {
        guild = guild_;
        anchor = new SwitchAnchor();
        clock = vm.getBlockTimestamp();
        for (uint256 i; i < ACTORS; ++i) {
            _setGuardians(i, i);
        }
    }

    modifier onClock() {
        vm.warp(clock);
        _;
    }

    function actor(uint256 seed) public pure returns (address) {
        return address(uint160(0x90000 + seed % ACTORS));
    }

    // --- collection actions -----------------------------------------------------------------------

    function mint(uint256 who, uint8 kind, uint8 did) external onClock {
        address to = actor(who);
        uint256 id = badges.length + 1;
        if (kind % 3 == 0) {
            _send(AUTHORITY, abi.encodeCall(guild.mintImdExclusive, (to)), "");
            badges.push(BadgeModel(to, 0, 0, 0, 0, address(0)));
        } else if (kind % 3 == 1) {
            _send(to, abi.encodeCall(guild.mintProofHouse, ()), "");
            badges.push(BadgeModel(to, 1, 0, 0, 0, address(0)));
        } else {
            uint8 index = uint8(1 + did % DIDS);
            uint256 taken = boundTo[index];
            bytes memory refusal = taken == 0 ? bytes("") : abi.encodeWithSelector(Guild.DidInUse.selector, taken);
            if (_send(to, abi.encodeCall(guild.mintAtprotoBridge, (_did(index))), refusal)) {
                badges.push(BadgeModel(to, 3, 0, index, 0, address(0)));
                boundTo[index] = id;
            }
        }
    }

    function bindDid(uint256 seed, uint8 did) external onClock {
        if (badges.length == 0) return;
        uint256 id = 1 + seed % badges.length;
        BadgeModel storage badge = badges[id - 1];
        uint8 index = uint8(1 + did % DIDS);
        bytes memory refusal;
        if (badge.cohort != 3) refusal = abi.encodeWithSelector(Guild.NotAtprotoBadge.selector, id);
        else if (boundTo[index] != 0) refusal = abi.encodeWithSelector(Guild.DidInUse.selector, boundTo[index]);
        if (_send(badge.owner, abi.encodeCall(guild.bindAtDid, (id, _did(index))), refusal)) {
            boundTo[badge.did] = 0;
            badge.did = index;
            boundTo[index] = id;
        }
    }

    function setLabel(uint256 seed, bytes32 label) external onClock {
        if (badges.length == 0) return;
        uint256 id = 1 + seed % badges.length;
        _send(badges[id - 1].owner, abi.encodeCall(guild.setSwornTileLabel, (id, label)), "");
        badges[id - 1].label = label;
    }

    function approveBadge(uint256 seed, uint256 who) external onClock {
        if (badges.length == 0) return;
        uint256 id = 1 + seed % badges.length;
        _send(badges[id - 1].owner, abi.encodeCall(guild.approve, (actor(who), id)), "");
        badges[id - 1].approved = actor(who);
    }

    /// @dev The approved wallet moves the badge when there is one, otherwise its holder.
    function transferBadge(uint256 seed, uint256 who) external onClock {
        if (badges.length == 0) return;
        uint256 id = 1 + seed % badges.length;
        BadgeModel storage badge = badges[id - 1];
        address to = actor(who);
        bytes memory refusal;
        if (badge.lockState != 0) refusal = abi.encodeWithSelector(Guild.BadgeLocked.selector, id);
        address caller = badge.approved == address(0) ? badge.owner : badge.approved;
        if (_send(caller, abi.encodeCall(guild.transferFrom, (badge.owner, to, id)), refusal)) {
            if (to != badge.owner) {
                boundTo[badge.did] = 0;
                badge.did = 0;
            }
            badge.owner = to;
            badge.approved = address(0);
        }
    }

    function lockBadge(uint256 seed, bool external_) external onClock {
        if (badges.length == 0) return;
        uint256 id = 1 + seed % badges.length;
        BadgeModel storage badge = badges[id - 1];
        bytes memory refusal;
        if (badge.lockState != 0) refusal = abi.encodeWithSelector(Guild.BadgeLocked.selector, id);
        bytes memory data = external_
            ? abi.encodeCall(guild.lockToExternalBadge, (id, address(anchor)))
            : abi.encodeCall(guild.lockAsBadge, (id));
        if (_send(badge.owner, data, refusal)) badge.lockState = external_ ? 2 : 1;
    }

    function unlockBadge(uint256 seed, bool external_, bool flipAnchor) external onClock {
        if (flipAnchor) anchor.toggle();
        if (badges.length == 0) return;
        uint256 id = 1 + seed % badges.length;
        BadgeModel storage badge = badges[id - 1];
        bytes memory refusal;
        if (badge.lockState != (external_ ? 2 : 1)) {
            refusal = abi.encodeWithSelector(Guild.WrongLockState.selector, id, badge.lockState);
        } else if (external_ && !anchor.willing()) {
            refusal = abi.encodeWithSelector(Guild.AnchorRefusedUnlock.selector, id, address(anchor));
        }
        bytes memory data = external_
            ? abi.encodeCall(guild.unlockFromExternalBadge, (id))
            : abi.encodeCall(guild.unlockFromBadge, (id));
        if (_send(badge.owner, data, refusal)) badge.lockState = 0;
    }

    // --- recovery actions -------------------------------------------------------------------------

    function setGuardians(uint256 who, uint256 rotation) external onClock {
        _setGuardians(who % ACTORS, rotation);
    }

    /// @dev Two destinations per wallet, so that random votes meet often enough to schedule.
    function vote(uint256 who, uint256 voterSeed, bool second) public onClock {
        address wallet = actor(who);
        address voter = actor(voterSeed);
        address to = actor(who % ACTORS + (second ? 2 : 1));
        WalletModel storage w = wallets[wallet];
        bytes memory refusal;
        bool expired = _hasExpired(w);
        if (!_isGuardian(w, voter)) {
            refusal = abi.encodeWithSelector(Guild.NotGuardian.selector, wallet, voter);
        } else if (!expired && _countedVote(wallet, voter) == to) {
            refusal = abi.encodeWithSelector(Guild.AlreadyApproved.selector, voter, to);
        }
        if (!_send(voter, abi.encodeCall(guild.initiateOrApproveRecovery, (wallet, to)), refusal)) return;
        if (expired) {
            _voidRecovery(wallet);
            ++expiredResets;
        }
        if (votes[wallet][voter] == to) ++repeatedAfterLapse;
        votes[wallet][voter] = to;
        votedAt[wallet][voter] = clock;
        uint256 agreeing;
        uint256 everAgreed;
        for (uint256 i; i < ACTORS; ++i) {
            if (_countedVote(wallet, actor(i)) == to) ++agreeing;
            if (votes[wallet][actor(i)] == to) ++everAgreed;
        }
        if (agreeing < 2 && everAgreed >= 2 && w.destination != to) ++missedByLapse;
        if (agreeing >= 2 && w.destination != to) {
            w.destination = to;
            w.scheduledAt = clock;
            w.supplyWhenScheduled = badges.length;
            _clearVotes(wallet);
        }
    }

    /// @dev A lapsed vote is still something the wallet may cancel, as docs/SECURITY.md says.
    function cancel(uint256 who) external onClock {
        address wallet = actor(who);
        bool standing = wallets[wallet].destination != address(0);
        for (uint256 i; i < ACTORS; ++i) {
            if (votes[wallet][actor(i)] != address(0)) standing = true;
        }
        bytes memory refusal = standing ? bytes("") : abi.encodeWithSelector(Guild.NoRecovery.selector, wallet);
        if (_send(wallet, abi.encodeCall(guild.cancelRecovery, ()), refusal)) _voidRecovery(wallet);
    }

    /// @dev A plain step, or a jump onto an edge of a scheduled window or of a vote's seven days.
    function advance(uint256 who, uint256 step, uint8 edge) public {
        WalletModel storage w = wallets[actor(who)];
        uint256 target = clock + bound(step, 0, 2 days);
        if (w.destination != address(0) && edge % 6 < 4) {
            uint256 ready = w.scheduledAt + 2 days;
            uint256[4] memory edges = [ready - 1, ready, ready + 7 days, ready + 7 days + 1];
            if (edges[edge % 6] >= clock) target = edges[edge % 6];
        } else if (edge % 4 < 2) {
            address voter = w.guardians[step % 3];
            uint256 lapse = votedAt[actor(who)][voter] + 7 days + edge % 2;
            if (votes[actor(who)][voter] != address(0) && lapse >= clock) target = lapse;
        }
        clock = target;
        vm.warp(target);
    }

    /// @dev Lists one or two ids: mostly the wallet's own, sometimes foreign, later or missing ones.
    function execute(uint256 who, uint256 firstSeed, uint256 secondSeed, uint8 mode) public onClock {
        address wallet = actor(who);
        WalletModel storage w = wallets[wallet];
        address to = w.destination;
        address caller = mode % 8 == 7 || to == address(0) ? actor(firstSeed) : to;
        uint256[] memory ids = new uint256[](mode % 16 == 3 ? 0 : 1 + (mode / 16) % 2);
        for (uint256 i; i < ids.length; ++i) {
            ids[i] = _pick(wallet, i == 0 ? firstSeed : secondSeed, mode % 8 == 6);
        }
        bool batch = mode % 2 == 0;
        bytes memory refusal = _predictExecution(w, wallet, caller, ids);
        bytes memory data = batch
            ? abi.encodeCall(guild.executeBadgeRecoveryBatch, (wallet, ids))
            : abi.encodeCall(guild.executeBadgeRecovery, (wallet, ids));
        if (!_send(caller, data, refusal)) return;
        for (uint256 i; i < ids.length; ++i) {
            BadgeModel storage badge = badges[ids[i] - 1];
            if (badge.lockState != 0) ++recoveredWhileLocked;
            ++recoveredBadges;
            // Only the owner and the token approval change. Lock, DID and label travel along.
            badge.owner = to;
            badge.approved = address(0);
        }
        if (!batch) _voidRecovery(wallet);
    }

    /// @dev Two votes, a jump into the window and one execution, to reach deep states often. One time
    ///      in four the first vote is in, or just past, its last counted second when the next comes.
    function recoverNow(uint256 who, uint256 seed, uint8 edge) external {
        address[3] memory guardians = wallets[actor(who)].guardians;
        vote(who, uint160(guardians[0]) - 0x90000, edge % 2 == 0);
        if (edge % 4 == 0) advance(who, 0, uint8(4 + seed % 2));
        vote(who, uint160(guardians[1]) - 0x90000, edge % 2 == 0);
        advance(who, 0, edge);
        execute(who, seed, seed / 7, uint8(seed));
    }

    // --- checks -----------------------------------------------------------------------------------

    function checkBadges() external view {
        uint256[4] memory minted;
        uint256[4] memory lockedCount;
        uint256[ACTORS] memory balances;
        uint256 weightZero;
        uint256 weightCore;
        for (uint256 i; i < badges.length; ++i) {
            BadgeModel memory badge = badges[i];
            uint256 id = i + 1;
            assertEq(guild.ownerOf(id), badge.owner, "owner");
            assertEq(uint8(guild.cohortOf(id)), badge.cohort, "cohort");
            assertEq(uint8(guild.lockStateOf(id)), badge.lockState, "lock state");
            assertEq(guild.locked(id), badge.lockState != 0, "locked");
            assertEq(guild.externalAnchorOf(id), badge.lockState == 2 ? address(anchor) : address(0), "anchor");
            assertEq(guild.atDidOf(id), badge.did == 0 ? "" : _did(badge.did), "DID");
            assertEq(guild.tileLabelOf(id), badge.label, "label");
            assertEq(guild.getApproved(id), badge.approved, "approval");
            ++minted[badge.cohort];
            ++balances[uint160(badge.owner) - 0x90000];
            uint256 weight = guild.activeWeightWad(id);
            if (badge.lockState == 0) assertEq(weight, 0, "unlocked weight");
            else ++lockedCount[badge.cohort];
            if (badge.cohort == 0) weightZero += weight;
            else weightCore += weight;
        }
        for (uint8 i; i < 4; ++i) {
            assertEq(guild.cohortMinted(Guild.Cohort(i)), minted[i], "minted");
            assertEq(guild.cohortLockedCount(Guild.Cohort(i)), lockedCount[i], "locked count");
        }
        _checkBucket(weightZero, 0.02e18, lockedCount[0]);
        _checkBucket(weightCore, 0.98e18, lockedCount[1] + lockedCount[2] + lockedCount[3]);
        for (uint256 i; i < ACTORS; ++i) {
            assertEq(guild.balanceOf(actor(i)), balances[i], "balance");
        }
        for (uint8 i = 1; i <= DIDS; ++i) {
            assertEq(guild.tokenIdOfDid(_did(i)), boundTo[i], "DID index");
        }
        assertEq(guild.tokenIdOfDid(""), 0, "empty DID bound");
        assertEq(guild.totalSupply(), badges.length, "supply");
        assertEq(address(guild).balance, 0, "ether");
    }

    function checkRecoveries() external onClock {
        for (uint256 i; i < ACTORS; ++i) {
            address wallet = actor(i);
            WalletModel memory w = wallets[wallet];
            assertEq(guild.epoch(wallet), w.epoch, "epoch");
            (address to, uint256 readyAt) = guild.recoveryOf(wallet);
            (uint256 expiresAt, uint256 maxTokenId) = guild.recoveryBounds(wallet);
            bool standing = w.destination != address(0);
            assertEq(to, w.destination, "destination");
            assertEq(readyAt, standing ? w.scheduledAt + 2 days : 0, "readyAt");
            assertEq(expiresAt, standing ? w.scheduledAt + 9 days : 0, "expiresAt");
            assertEq(maxTokenId, standing ? w.supplyWhenScheduled : 0, "snapshot");
            for (uint256 j; j < ACTORS; ++j) {
                assertEq(
                    guild.recoveryApprovalOf(wallet, actor(j)),
                    _hasExpired(wallets[wallet]) ? address(0) : _countedVote(wallet, actor(j)),
                    "vote"
                );
            }
            address[3] memory guardians = guild.guardiansOf(wallet);
            for (uint256 j; j < 3; ++j) {
                assertEq(guardians[j], w.guardians[j], "guardian");
            }
        }
    }

    // --- internals --------------------------------------------------------------------------------

    function _checkBucket(uint256 total, uint256 bucket, uint256 count) private pure {
        assertLe(total, bucket, "bucket exceeded");
        // Rounding down may lose less than one wei per locked badge, and an empty bucket weighs zero.
        if (count == 0) assertEq(total, 0, "weight without a lock");
        else assertGt(total + count, bucket, "bucket underfilled");
    }

    function _send(address from, bytes memory data, bytes memory refusal) private returns (bool ok) {
        bytes memory result;
        vm.prank(from);
        (ok, result) = address(guild).call(data);
        assertEq(ok, refusal.length == 0, "outcome differs from the model");
        if (!ok) assertEq(result, refusal, "wrong error");
    }

    function _predictExecution(WalletModel storage w, address wallet, address caller, uint256[] memory ids)
        private
        returns (bytes memory)
    {
        if (w.destination == address(0)) return abi.encodeWithSelector(Guild.NoRecovery.selector, wallet);
        if (caller != w.destination) {
            return abi.encodeWithSelector(Guild.NotNewWallet.selector, caller, w.destination);
        }
        if (clock < w.scheduledAt + 2 days) {
            ++refusedEarly;
            return abi.encodeWithSelector(Guild.RecoveryNotReady.selector, w.scheduledAt + 2 days);
        }
        if (clock > w.scheduledAt + 9 days) {
            ++refusedExpired;
            return abi.encodeWithSelector(Guild.RecoveryExpired.selector, w.scheduledAt + 9 days);
        }
        if (ids.length == 0) return abi.encodeWithSelector(Guild.EmptyTokenList.selector);
        for (uint256 i; i < ids.length; ++i) {
            if (ids[i] > w.supplyWhenScheduled) {
                ++refusedAfterSnapshot;
                return abi.encodeWithSelector(Guild.TokenAfterRecoverySnapshot.selector, ids[i], w.supplyWhenScheduled);
            }
            if (ids[i] == 0) return abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0);
            address owner = i == 1 && ids[1] == ids[0] ? w.destination : badges[ids[i] - 1].owner;
            if (owner != wallet) {
                return abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, wallet, ids[i], owner);
            }
        }
        return "";
    }

    function _pick(address wallet, uint256 seed, bool any) private view returns (uint256) {
        uint256 count = badges.length;
        if (any || count == 0) return seed % (count + 2); // includes 0 and one past the supply
        for (uint256 i; i < count; ++i) {
            uint256 index = (seed % count + i) % count;
            if (badges[index].owner == wallet) return index + 1;
        }
        return 1 + seed % count;
    }

    function _setGuardians(uint256 who, uint256 rotation) private {
        address wallet = actor(who);
        address[3] memory guardians;
        for (uint256 i; i < 3; ++i) {
            guardians[i] = actor(who + 1 + (rotation % 4 + i) % 4);
        }
        _send(wallet, abi.encodeCall(guild.setGuardians, (guardians)), "");
        wallets[wallet].guardians = guardians;
        _voidRecovery(wallet);
    }

    function _voidRecovery(address wallet) private {
        WalletModel storage w = wallets[wallet];
        ++w.epoch;
        w.destination = address(0);
        w.scheduledAt = 0;
        w.supplyWhenScheduled = 0;
        _clearVotes(wallet);
    }

    function _clearVotes(address wallet) private {
        for (uint256 i; i < ACTORS; ++i) {
            delete votes[wallet][actor(i)];
            delete votedAt[wallet][actor(i)];
        }
    }

    function _hasExpired(WalletModel storage w) private view returns (bool) {
        return w.destination != address(0) && clock > w.scheduledAt + 9 days;
    }

    /// @dev A vote counts through the seventh day after it was cast.
    function _countedVote(address wallet, address voter) private view returns (address) {
        return clock > votedAt[wallet][voter] + 7 days ? address(0) : votes[wallet][voter];
    }

    function _isGuardian(WalletModel storage w, address who) private view returns (bool) {
        return who == w.guardians[0] || who == w.guardians[1] || who == w.guardians[2];
    }

    function _did(uint8 index) private pure returns (string memory) {
        bytes memory did = "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa";
        did[31] = bytes1(uint8(0x61 + index));
        return string(did);
    }
}

contract GuildRecoveryInvariantTest is ScoreTestBase {
    RecoveryHandler private handler;

    function setUp() public override {
        super.setUp();
        handler = new RecoveryHandler(guild);
        bytes4[] memory selectors = new bytes4[](13);
        selectors[0] = handler.mint.selector;
        selectors[1] = handler.bindDid.selector;
        selectors[2] = handler.setLabel.selector;
        selectors[3] = handler.approveBadge.selector;
        selectors[4] = handler.transferBadge.selector;
        selectors[5] = handler.lockBadge.selector;
        selectors[6] = handler.unlockBadge.selector;
        selectors[7] = handler.setGuardians.selector;
        selectors[8] = handler.vote.selector;
        selectors[9] = handler.cancel.selector;
        selectors[10] = handler.advance.selector;
        selectors[11] = handler.execute.selector;
        selectors[12] = handler.recoverNow.selector;
        targetSelector(FuzzSelector(address(handler), selectors));
        targetContract(address(handler));
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 100
    function invariant_BadgesFollowTheJournalThroughRecoveries() public view {
        handler.checkBadges();
    }

    /// forge-config: default.invariant.runs = 64
    /// forge-config: default.invariant.depth = 100
    function invariant_OnlyAStandingQuorumSchedulesARecovery() public {
        handler.checkRecoveries();
    }

    /// @dev The handler really reaches a recovery of a locked badge and every hardened refusal.
    function test_HandlerReachesEveryHardenedOutcome() public {
        // Actor 0, whose guardians are actors 1, 2 and 3, with a locked DID badge and a plain one.
        handler.mint(0, 2, 0);
        handler.mint(0, 1, 0);
        handler.lockBadge(0, true);
        handler.vote(0, 1, false);
        handler.vote(0, 2, false);
        handler.mint(0, 1, 0);
        handler.advance(0, 0, 0);
        handler.execute(0, 0, 0, 0);
        assertEq(handler.refusedEarly(), 1);
        handler.advance(0, 0, 1);
        handler.execute(0, 2, 0, 0);
        assertEq(handler.refusedAfterSnapshot(), 1);
        handler.execute(0, 0, 0, 0);
        assertEq(handler.recoveredBadges(), 1);
        assertEq(handler.recoveredWhileLocked(), 1);
        assertEq(guild.ownerOf(1), handler.actor(1));
        handler.advance(0, 0, 2);
        handler.advance(0, 0, 3);
        handler.execute(0, 1, 0, 0);
        assertEq(handler.refusedExpired(), 1);
        handler.vote(0, 3, false);
        assertEq(handler.expiredResets(), 1);
        // That lone vote lapses, so the next guardian's does not schedule; repeating it does.
        handler.checkRecoveries();
        handler.advance(0, 2, 0);
        handler.checkRecoveries();
        handler.advance(0, 2, 1);
        handler.checkRecoveries();
        handler.vote(0, 1, false);
        assertEq(handler.missedByLapse(), 1);
        handler.vote(0, 3, false);
        assertEq(handler.repeatedAfterLapse(), 1);
        (address to,) = guild.recoveryOf(handler.actor(0));
        assertEq(to, handler.actor(1));
        handler.checkBadges();
        handler.checkRecoveries();
    }

    /// @dev A vote that no longer counts can still be cancelled, once, and leaves nothing behind.
    function test_LapsedVoteCanStillBeCancelledOnce() public {
        handler.vote(0, 1, false);
        handler.advance(0, 0, 1);
        address wallet = handler.actor(0);
        assertEq(guild.recoveryApprovalOf(wallet, handler.actor(1)), address(0));
        uint256 epoch = guild.epoch(wallet);
        handler.cancel(0);
        assertEq(guild.epoch(wallet), epoch + 1);
        vm.prank(wallet);
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, wallet));
        guild.cancelRecovery();
        handler.vote(0, 1, false);
        (address to,) = guild.recoveryOf(wallet);
        assertEq(to, address(0));
        handler.checkRecoveries();
    }
}
