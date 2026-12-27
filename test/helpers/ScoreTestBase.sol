// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {ScoreboardHook} from "../../src/MasterScoreboardHook.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {MockArtRung, MockSoundRung, MockRung} from "../../src/mocks/MockRungs.sol";

/// @dev Same implementation as the launched hook, with a test-only signing authority.
contract SigningScoreboard is ScoreboardHook {
    constructor(address key, address first, address second) ScoreboardHook(key, first, second) {}
}

abstract contract ScoreTestBase is Test {
    uint256 internal constant SIGNING_KEY = uint256(keccak256("scoreboard tests only"));
    address internal constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    string internal constant POINTER = "ipfs://score-evidence";

    SigningScoreboard internal hook;
    MockArtRung internal art;
    MockSoundRung internal sound;
    GuildCaspr12K internal guild;
    address internal alice;
    address internal bob;
    uint256 internal serial;

    function setUp() public virtual {
        vm.chainId(11_155_111);
        vm.warp(1_000_000);
        alice = makeAddr("score Alice");
        bob = makeAddr("score Bob");
        art = new MockArtRung();
        sound = new MockSoundRung();
        hook = new SigningScoreboard(vm.addr(SIGNING_KEY), address(art), address(sound));
        guild = new GuildCaspr12K(address(hook), AUTHORITY);
    }

    function _sign(bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNING_KEY, digest);
        return abi.encodePacked(r, s, v);
    }

    function _prepare(address player, MockRung source, uint256 score)
        internal
        returns (HouseCollections.ScoreAuthorization memory authorization)
    {
        vm.prank(player);
        uint256 id = source.mint();
        uint256 nonce = ++serial;
        authorization = HouseCollections.ScoreAuthorization({
            player: player,
            level: 6,
            score: score,
            replayHash: keccak256(abi.encode(player, address(source), id, nonce)),
            pointerHash: keccak256(bytes(POINTER)),
            sourceCollection: address(source),
            sourceTokenId: id,
            modeId: 9,
            setId: 43,
            nonce: nonce,
            deadline: block.timestamp + 1 days
        });
    }

    function _mint(HouseCollections.ScoreAuthorization memory authorization, bool oneTx) internal returns (uint256 id) {
        bytes memory certificate = _sign(hook.scoreDigest(authorization));
        if (!oneTx) hook.attestScore(authorization, certificate);
        vm.prank(authorization.player);
        id = oneTx
            ? hook.scoreboardMintWithSig(authorization, POINTER, certificate)
            : hook.scoreboardMint(authorization, POINTER);
    }
}
