// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {DeploySepolia} from "../../script/DeploySepolia.s.sol";
import {MasterScoreboardHook} from "../../src/MasterScoreboardHook.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";
import {MockArtRung, MockSoundRung} from "../../src/mocks/MockRungs.sol";

/// @notice The contracts exactly as the launch script makes them, with no test subclass.
contract LaunchSurfaceTest is Test {
    address private constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    MockArtRung private art;
    MasterScoreboardHook private hook;
    Guild private guild;
    address private player;

    function setUp() public {
        vm.chainId(11_155_111);
        (art,, hook, guild) = new DeploySepolia().run();
        player = makeAddr("player");
    }

    function test_ScoreboardIdentityAndPublishedSigningDomain() public view {
        assertEq(hook.name(), "Master Scoreboard Counter");
        assertEq(hook.symbol(), "MCOUNT");
        assertEq(hook.MAX_SUPPLY(), 100_000);
        (
            bytes1 fields,
            string memory name,
            string memory version,
            uint256 chainId,
            address verifier,
            bytes32 salt,
            uint256[] memory extensions
        ) = hook.eip712Domain();
        assertEq(fields, hex"0f");
        assertEq(name, "Master Scoreboard Counter");
        assertEq(version, "2");
        assertEq(chainId, 11_155_111);
        assertEq(verifier, address(hook));
        assertEq(salt, bytes32(0));
        assertEq(extensions.length, 0);
    }

    /// @dev The launched bytecode takes no signature but the fixed authority's: not one from the
    ///      deployer, the player or any other key, for a score or for a new collection.
    function testFuzz_LaunchedScoreboardRefusesEveryOtherKey(uint256 key) public {
        key = bound(key, 1, 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364140);
        assertNotEq(vm.addr(key), AUTHORITY);
        vm.prank(player);
        uint256 id = art.mint();
        HouseCollections.ScoreAuthorization memory a = HouseCollections.ScoreAuthorization({
            player: player,
            level: 1,
            score: 1,
            replayHash: keccak256("replay"),
            pointerHash: keccak256("ipfs://run"),
            sourceCollection: address(art),
            sourceTokenId: id,
            modeId: 1,
            setId: 1,
            nonce: 0,
            deadline: block.timestamp
        });
        bytes memory certificate = _signWith(key, hook.scoreDigest(a));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.attestScore(a, certificate);
        vm.prank(player);
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.scoreboardMintWithSig(a, "ipfs://run", certificate);
        // Nor may the authority itself skip the certificate.
        a.player = AUTHORITY;
        vm.prank(AUTHORITY);
        vm.expectRevert(HouseCollections.ScoreNotAttested.selector);
        hook.scoreboardMint(a, "ipfs://run");
        MockSoundRung extra = new MockSoundRung();
        certificate = _signWith(key, hook.collectionDigest(address(extra)));
        vm.expectRevert(HouseCollections.InvalidCertificate.selector);
        hook.registerCollection(address(extra), certificate);
        assertEq(hook.totalSupply(), 0);
    }

    /// @dev Callers of the earlier guild use these fifteen signatures. They are spelled out as text so
    ///      that a renamed function or a changed type fails here, and are called as static calls.
    function test_FifteenRequiredViewsKeepTheirSignaturesAndAnswers() public {
        string memory did = "did:plc:abcdefghijklmnopqrstuvwx";
        bytes32 label = keccak256("label");
        vm.prank(AUTHORITY);
        guild.mintImdExclusive(player);
        vm.startPrank(player);
        guild.mintAtprotoBridge(did);
        guild.setSwornTileLabel(2, label);
        guild.lockAsBadge(2);
        vm.stopPrank();
        _view(abi.encodeWithSignature("COHORT_CAP()"), abi.encode(uint256(3000)));
        _view(abi.encodeWithSignature("IMD_BUCKET_BPS()"), abi.encode(uint256(200)));
        _view(abi.encodeWithSignature("CORE_BUCKET_BPS()"), abi.encode(uint256(9800)));
        _view(abi.encodeWithSignature("totalSupply()"), abi.encode(uint256(2)));
        _view(abi.encodeWithSignature("cohortMinted(uint8)", 3), abi.encode(uint256(1)));
        _view(abi.encodeWithSignature("cohortLockedCount(uint8)", 3), abi.encode(uint256(1)));
        _view(abi.encodeWithSignature("ownerOf(uint256)", 2), abi.encode(player));
        _view(abi.encodeWithSignature("cohortOf(uint256)", 2), abi.encode(uint8(3)));
        _view(abi.encodeWithSignature("casprFaceOf(uint256)", 2), abi.encode(uint8(1)));
        _view(abi.encodeWithSignature("lockStateOf(uint256)", 2), abi.encode(uint8(1)));
        _view(abi.encodeWithSignature("locked(uint256)", 2), abi.encode(true));
        _view(abi.encodeWithSignature("activeWeightWad(uint256)", 2), abi.encode(uint256(0.98e18)));
        _view(abi.encodeWithSignature("atDidOf(uint256)", 2), abi.encode(did));
        _view(abi.encodeWithSignature("tileLabelOf(uint256)", 2), abi.encode(label));
        uint256[] memory ids = new uint256[](2);
        ids[0] = 2;
        ids[1] = 1;
        uint8[] memory faces = new uint8[](2);
        faces[0] = 1;
        bytes32[] memory labels = new bytes32[](2);
        labels[0] = label;
        _view(
            abi.encodeWithSignature("stackedAvatarHash(uint256[])", ids),
            abi.encode(keccak256(abi.encode(ids, faces, labels)))
        );
        assertEq(IExternalBadgeAnchor.canUnlock.selector, bytes4(keccak256("canUnlock(address,uint256,address)")));
    }

    function test_CohortArgumentsOutsideTheFourRevert() public view {
        (bool minted,) = address(guild).staticcall(abi.encodeWithSignature("cohortMinted(uint8)", 4));
        (bool lockedCount,) = address(guild).staticcall(abi.encodeWithSignature("cohortLockedCount(uint8)", 4));
        assertFalse(minted || lockedCount);
    }

    /// @dev Nothing on the launched pair answers to an administrator, an upgrade or an ERC-20 mint.
    function test_NoAdministrativeEntryPointsExist() public {
        string[8] memory calls = [
            "owner()",
            "transferOwnership(address)",
            "upgradeToAndCall(address,bytes)",
            "initialize()",
            "pause()",
            "withdraw()",
            "setAuthority(address)",
            "decimals()"
        ];
        for (uint256 i; i < calls.length; ++i) {
            bytes memory data = abi.encodeWithSignature(calls[i], AUTHORITY, uint256(64), uint256(0));
            vm.startPrank(AUTHORITY);
            (bool onHook,) = address(hook).call(data);
            (bool onGuild,) = address(guild).call(data);
            vm.stopPrank();
            assertFalse(onHook || onGuild, calls[i]);
        }
    }

    function _view(bytes memory call_, bytes memory expected) private view {
        (bool ok, bytes memory answer) = address(guild).staticcall(call_);
        assertTrue(ok);
        assertEq(answer, expected);
    }

    function _signWith(uint256 key, bytes32 digest) private pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }
}
