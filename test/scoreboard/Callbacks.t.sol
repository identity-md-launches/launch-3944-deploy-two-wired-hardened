// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {ScoreboardHook} from "../../src/MasterScoreboardHook.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract ScoreReceiver is IERC721Receiver {
    ScoreboardHook private immutable hook;
    GuildCaspr12K private immutable guild;
    bytes private reenterData;
    bool private reject;
    bool private mintBadge;
    bool public attempted;
    bool public reenterSucceeded;
    bytes4 public reenterError;
    uint256 public observedSupply;
    uint256 public observedCount;
    uint256 public badgeId;

    constructor(ScoreboardHook hook_, GuildCaspr12K guild_) {
        hook = hook_;
        guild = guild_;
    }

    function configure(bytes calldata reenter, bool reject_, bool mintBadge_) external {
        reenterData = reenter;
        reject = reject_;
        mintBadge = mintBadge_;
    }

    function mint(
        HouseCollections.ScoreAuthorization calldata a,
        string calldata pointer,
        bytes calldata cert,
        bool oneTx
    ) external returns (uint256) {
        return oneTx ? hook.scoreboardMintWithSig(a, pointer, cert) : hook.scoreboardMint(a, pointer);
    }

    function onERC721Received(address, address, uint256 tokenId, bytes calldata) external returns (bytes4) {
        if (msg.sender != address(hook)) return IERC721Receiver.onERC721Received.selector;
        observedSupply = hook.totalSupply();
        observedCount = hook.masterNFT().masterCount();
        require(hook.ownerOf(tokenId) == address(this), "owner not settled");
        ScoreboardHook.Receipt memory receipt = hook.receiptOf(tokenId);
        require(hook.replayReceipt(receipt.replayHash) == tokenId, "replay not settled");
        require(hook.sourceReceipt(receipt.sourceCollection, receipt.sourceTokenId) == tokenId, "source not settled");
        if (reenterData.length != 0) {
            attempted = true;
            bytes memory result;
            (reenterSucceeded, result) = address(hook).call(reenterData);
            if (!reenterSucceeded && result.length >= 4) reenterError = bytes4(result);
        }
        if (mintBadge) badgeId = guild.mintGameLeader();
        return reject ? bytes4(0) : IERC721Receiver.onERC721Received.selector;
    }
}

contract ScoreCallbacksTest is ScoreTestBase {
    function testFuzz_ReceiverCannotReenterEitherMintPath(bool firstOneTx, bool secondOneTx) public {
        ScoreReceiver receiver = new ScoreReceiver(hook, guild);
        HouseCollections.ScoreAuthorization memory a = _prepare(address(receiver), art, 20);
        HouseCollections.ScoreAuthorization memory b = _prepare(address(receiver), sound, 30);
        bytes memory aSig = _sign(hook.scoreDigest(a));
        bytes memory bSig = _sign(hook.scoreDigest(b));
        if (!firstOneTx) hook.attestScore(a, aSig);
        if (!secondOneTx) hook.attestScore(b, bSig);
        bytes memory data = secondOneTx
            ? abi.encodeCall(hook.scoreboardMintWithSig, (b, POINTER, bSig))
            : abi.encodeCall(hook.scoreboardMint, (b, POINTER));
        receiver.configure(data, false, true);
        receiver.mint(a, POINTER, aSig, firstOneTx);
        assertTrue(receiver.attempted());
        assertFalse(receiver.reenterSucceeded());
        assertEq(receiver.reenterError(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(receiver.observedSupply(), 1);
        assertEq(receiver.observedCount(), 1);
        assertEq(hook.totalSupply(), 1);
        assertTrue(hook.nonceUsed(address(receiver), a.nonce));
        assertFalse(hook.nonceUsed(address(receiver), b.nonce));
        assertEq(guild.ownerOf(receiver.badgeId()), address(receiver));
        receiver.configure("", false, false);
        assertEq(receiver.mint(b, POINTER, bSig, secondOneTx), 2);
    }

    function testFuzz_ReceiverRefusalRollsBackAllStateAndNestedGuildMint(bool oneTx) public {
        ScoreReceiver receiver = new ScoreReceiver(hook, guild);
        HouseCollections.ScoreAuthorization memory a = _prepare(address(receiver), art, 20);
        bytes memory sig = _sign(hook.scoreDigest(a));
        if (!oneTx) hook.attestScore(a, sig);
        receiver.configure("", true, true);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(receiver)));
        receiver.mint(a, POINTER, sig, oneTx);
        assertEq(hook.totalSupply(), 0);
        assertEq(hook.masterNFT().masterCount(), 0);
        assertEq(hook.replayReceipt(a.replayHash), 0);
        assertEq(hook.sourceReceipt(address(art), a.sourceTokenId), 0);
        assertEq(hook.bestScore(address(receiver)), 0);
        assertEq(hook.bestReceiptId(address(receiver)), 0);
        assertEq(hook.qualifiedCount(), 0);
        assertFalse(hook.nonceUsed(address(receiver), a.nonce));
        assertFalse(guild.hasMintedGameLeader(address(receiver)));
        assertEq(guild.totalSupply(), 0);
        assertEq(hook.isScoreAttested(a), !oneTx);
        receiver.configure("", false, true);
        assertEq(receiver.mint(a, POINTER, sig, oneTx), 1);
        assertEq(guild.totalSupply(), 1);
    }
}
