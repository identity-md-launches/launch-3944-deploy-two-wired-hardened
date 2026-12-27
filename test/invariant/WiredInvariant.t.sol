// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {ScoreboardHook} from "../../src/MasterScoreboardHook.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {MockRung} from "../../src/mocks/MockRungs.sol";

contract WiredHandler is Test {
    struct Entry {
        address player;
        address owner;
        uint256 score;
        uint8 level;
        uint8 mode;
        uint8 set;
        address source;
        uint256 sourceId;
        bytes32 replay;
        uint256 nonce;
    }

    struct BadgeModel {
        address owner;
        Guild.Cohort cohort;
        bool locked;
    }

    uint256 private constant KEY = uint256(keccak256("scoreboard tests only"));
    string private constant POINTER = "ipfs://invariant-run";
    ScoreboardHook private immutable hook;
    Guild private immutable guild;
    MockRung private immutable first;
    MockRung private immutable second;
    Entry[] private journal;
    BadgeModel[] private badges;
    uint256[5] private bestScore;
    uint256[5] private bestReceipt;
    bool[5] private mintedLeader;

    constructor(ScoreboardHook hook_, Guild guild_, MockRung first_, MockRung second_) {
        hook = hook_;
        guild = guild_;
        first = first_;
        second = second_;
    }

    function _actor(uint256 index) private pure returns (address) {
        return address(uint160(0x70000 + index % 5));
    }

    function play(uint256 seed, uint256 points, uint8 stage, uint8 mode, uint8 set, bool oneTx) external {
        uint256 index = seed % 5;
        address player = _actor(index);
        MockRung source = seed % 2 == 0 ? first : second;
        vm.prank(player);
        uint256 sourceId = source.mint();
        uint256 id = journal.length + 1;
        HouseCollections.ScoreAuthorization memory a = HouseCollections.ScoreAuthorization({
            player: player,
            level: 1 + stage % 6,
            score: points % 16,
            replayHash: keccak256(abi.encode(player, address(source), sourceId, id)),
            pointerHash: keccak256(bytes(POINTER)),
            sourceCollection: address(source),
            sourceTokenId: sourceId,
            modeId: 1 + mode % 9,
            setId: 1 + set % 43,
            nonce: id,
            deadline: block.timestamp + 1 days
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, hook.scoreDigest(a));
        bytes memory sig = abi.encodePacked(r, s, v);
        if (!oneTx) hook.attestScore(a, sig);
        vm.prank(player);
        uint256 minted = oneTx ? hook.scoreboardMintWithSig(a, POINTER, sig) : hook.scoreboardMint(a, POINTER);
        assertEq(minted, id);
        journal.push(
            Entry(player, player, a.score, a.level, a.modeId, a.setId, address(source), sourceId, a.replayHash, id)
        );
        if (bestReceipt[index] == 0 || a.score > bestScore[index]) {
            bestScore[index] = a.score;
            bestReceipt[index] = id;
        }
    }

    function transferReceipt(uint256 seed, uint8 to) external {
        if (journal.length == 0) return;
        uint256 index = seed % journal.length;
        Entry storage entry = journal[index];
        address next = _actor(to);
        vm.prank(entry.owner);
        hook.transferFrom(entry.owner, next, index + 1);
        entry.owner = next;
    }

    function attemptDuplicate(uint256 seed, bool oneTx) external {
        if (journal.length == 0) return;
        Entry memory entry = journal[seed % journal.length];
        HouseCollections.ScoreAuthorization memory a = HouseCollections.ScoreAuthorization({
            player: entry.player,
            level: entry.level,
            score: entry.score,
            replayHash: entry.replay,
            pointerHash: keccak256(bytes(POINTER)),
            sourceCollection: entry.source,
            sourceTokenId: entry.sourceId,
            modeId: entry.mode,
            setId: entry.set,
            nonce: entry.nonce,
            deadline: block.timestamp + 1 days
        });
        vm.expectRevert(HouseCollections.NonceAlreadyUsed.selector);
        vm.prank(entry.player);
        if (oneTx) hook.scoreboardMintWithSig(a, POINTER, "");
        else hook.scoreboardMint(a, POINTER);
    }

    function mintLeader(uint256 seed) external {
        uint256 index = seed % 5;
        address player = _actor(index);
        if (mintedLeader[index]) {
            vm.expectRevert(abi.encodeWithSelector(Guild.AlreadyMintedGameLeader.selector, player));
            vm.prank(player);
            guild.mintGameLeader();
        } else if (bestReceipt[index] == 0) {
            vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, player));
            vm.prank(player);
            guild.mintGameLeader();
        } else {
            vm.prank(player);
            assertEq(guild.mintGameLeader(), badges.length + 1);
            badges.push(BadgeModel(player, Guild.Cohort.GAME_LEADERS, false));
            mintedLeader[index] = true;
        }
    }

    function mintProof(uint256 seed) external {
        address player = _actor(seed);
        vm.prank(player);
        assertEq(guild.mintProofHouse(), badges.length + 1);
        badges.push(BadgeModel(player, Guild.Cohort.PROOF_HOUSE, false));
    }

    function toggleLock(uint256 seed) external {
        if (badges.length == 0) return;
        uint256 index = seed % badges.length;
        BadgeModel storage badge = badges[index];
        vm.prank(badge.owner);
        if (badge.locked) guild.unlockFromBadge(index + 1);
        else guild.lockAsBadge(index + 1);
        badge.locked = !badge.locked;
    }

    function transferBadge(uint256 seed, uint8 to) external {
        if (badges.length == 0) return;
        uint256 index = seed % badges.length;
        BadgeModel storage badge = badges[index];
        address next = _actor(to);
        if (badge.locked) vm.expectRevert(abi.encodeWithSelector(Guild.BadgeLocked.selector, index + 1));
        vm.prank(badge.owner);
        guild.transferFrom(badge.owner, next, index + 1);
        if (!badge.locked) badge.owner = next;
    }

    function checkJournalAndRanking() external view {
        assertEq(hook.totalSupply(), journal.length);
        assertEq(hook.masterNFT().masterCount(), journal.length);
        for (uint256 i; i < journal.length; ++i) {
            Entry memory entry = journal[i];
            uint256 id = i + 1;
            assertEq(hook.ownerOf(id), entry.owner);
            assertEq(hook.replayReceipt(entry.replay), id);
            assertEq(hook.sourceReceipt(entry.source, entry.sourceId), id);
            assertTrue(hook.nonceUsed(entry.player, entry.nonce));
            ScoreboardHook.Receipt memory receipt = hook.receiptOf(id);
            assertEq(receipt.player, entry.player);
            assertEq(receipt.score, entry.score);
            assertEq(receipt.level, entry.level);
            assertEq(receipt.modeId, entry.mode);
            assertEq(receipt.setId, entry.set);
            assertEq(receipt.pointer, POINTER);
        }
        uint256 leaders;
        uint256 balances;
        for (uint256 i; i < 5; ++i) {
            address actor = _actor(i);
            assertEq(hook.bestScore(actor), bestScore[i]);
            assertEq(hook.bestReceiptId(actor), bestReceipt[i]);
            assertEq(hook.isQualifiedTopScorer(actor), bestReceipt[i] != 0);
            if (bestReceipt[i] != 0) ++leaders;
            balances += hook.balanceOf(actor);
        }
        assertEq(hook.qualifiedCount(), leaders);
        assertEq(balances, journal.length);
    }

    function checkBadges() external view {
        uint256[4] memory minted;
        uint256[4] memory lockedCount;
        uint256 weights;
        for (uint256 i; i < badges.length; ++i) {
            BadgeModel memory badge = badges[i];
            uint256 id = i + 1;
            assertEq(guild.ownerOf(id), badge.owner);
            assertEq(uint8(guild.cohortOf(id)), uint8(badge.cohort));
            assertEq(guild.locked(id), badge.locked);
            ++minted[uint8(badge.cohort)];
            if (badge.locked) ++lockedCount[uint8(badge.cohort)];
            else assertEq(guild.activeWeightWad(id), 0);
            weights += guild.activeWeightWad(id);
        }
        for (uint8 i; i < 4; ++i) {
            assertEq(guild.cohortMinted(Guild.Cohort(i)), minted[i]);
            assertEq(guild.cohortLockedCount(Guild.Cohort(i)), lockedCount[i]);
            assertLe(minted[i], 3000);
        }
        uint256 balances;
        for (uint256 i; i < 5; ++i) {
            balances += guild.balanceOf(_actor(i));
            assertEq(guild.hasMintedGameLeader(_actor(i)), mintedLeader[i]);
        }
        assertEq(guild.totalSupply(), badges.length);
        assertEq(balances, badges.length);
        assertLe(weights, 0.98e18);
        assertEq(address(hook).balance, 0);
        assertEq(address(guild).balance, 0);
    }
}

contract WiredInvariantTest is ScoreTestBase {
    WiredHandler private handler;

    function setUp() public override {
        super.setUp();
        handler = new WiredHandler(hook, guild, art, sound);
        bytes4[] memory selectors = new bytes4[](7);
        selectors[0] = handler.play.selector;
        selectors[1] = handler.transferReceipt.selector;
        selectors[2] = handler.attemptDuplicate.selector;
        selectors[3] = handler.mintLeader.selector;
        selectors[4] = handler.mintProof.selector;
        selectors[5] = handler.toggleLock.selector;
        selectors[6] = handler.transferBadge.selector;
        targetSelector(FuzzSelector(address(handler), selectors));
        targetContract(address(handler));
    }

    function invariant_ReceiptsMatchJournalAndRanking() public view {
        handler.checkJournalAndRanking();
    }

    function invariant_BadgesConserveSupplyLocksAndWeight() public view {
        handler.checkBadges();
    }
}
