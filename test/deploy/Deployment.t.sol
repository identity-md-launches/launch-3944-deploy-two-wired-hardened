// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {DeploySepolia} from "../../script/DeploySepolia.s.sol";
import {MasterScoreboardHook} from "../../src/MasterScoreboardHook.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {MasterCountNFT} from "../../src/MasterCountNFT.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {MockArtRung, MockSoundRung} from "../../src/mocks/MockRungs.sol";

contract DeploymentProbe {
    function deploy(bytes memory code, bytes32 salt) external returns (address created) {
        assembly ("memory-safe") {
            created := create2(0, add(code, 32), mload(code), salt)
        }
        require(created != address(0), "constructor failed");
    }
}

contract DeploymentTest is Test {
    address private constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    function test_ScriptWiresRealHookCounterAndTwoSourcesWithFixedAuthority() public {
        vm.chainId(11_155_111);
        DeploySepolia script = new DeploySepolia();
        (MockArtRung art, MockSoundRung sound, MasterScoreboardHook hook, GuildCaspr12K guild) = script.run();
        assertEq(address(guild.scoreboardHook()), address(hook));
        assertEq(guild.authority(), AUTHORITY);
        assertEq(hook.collectionAuthority(), AUTHORITY);
        assertTrue(hook.registeredCollection(address(art)));
        assertTrue(hook.registeredCollection(address(sound)));
        assertEq(MasterCountNFT(address(hook.masterNFT())).scoreboard(), address(hook));
        assertEq(hook.totalSupply(), 0);
        assertEq(guild.totalSupply(), 0);
        assertEq(art.totalSupply(), 0);
        assertEq(sound.totalSupply(), 0);
        assertEq(guild.name(), "CASPr Guild Badges");
        assertEq(guild.symbol(), "CASPR");
        address player = makeAddr("unqualified");
        vm.prank(player);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotQualified.selector, player));
        guild.mintGameLeader();
        vm.prank(address(script));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotAuthority.selector, address(script)));
        guild.mintImdExclusive(player);
        vm.prank(AUTHORITY);
        guild.mintImdExclusive(player);
        _checkRuntime(address(art));
        _checkRuntime(address(sound));
        _checkRuntime(address(hook));
        _checkRuntime(address(hook.masterNFT()));
        _checkRuntime(address(guild));
    }

    function test_ScriptRefusesOtherChains() public {
        vm.chainId(1);
        DeploySepolia script = new DeploySepolia();
        vm.expectRevert(DeploySepolia.WrongChain.selector);
        script.run();
    }

    function test_FactoryDeploymentWithPredictedUnpopulatedDependencies() public {
        vm.chainId(11_155_111);
        DeploymentProbe factory = new DeploymentProbe();
        // Deterministic CREATE2 addresses of the actual bytecode, not placeholder dependencies.
        bytes memory artCode = type(MockArtRung).creationCode;
        bytes memory soundCode = type(MockSoundRung).creationCode;
        address art = _predict(address(factory), keccak256("art"), artCode);
        address sound = _predict(address(factory), keccak256("sound"), soundCode);
        bytes memory hookCode = abi.encodePacked(type(MasterScoreboardHook).creationCode, abi.encode(art, sound));
        address predictedHook = _predict(address(factory), keccak256("hook"), hookCode);
        bytes memory guildCode =
            abi.encodePacked(type(GuildCaspr12K).creationCode, abi.encode(predictedHook, AUTHORITY));
        assertLe(hookCode.length, 49_152);
        assertLe(guildCode.length, 49_152);
        // Each constructor works while its referenced dependencies still have no runtime code.
        GuildCaspr12K guild = GuildCaspr12K(factory.deploy(guildCode, keccak256("guild")));
        MasterScoreboardHook hook = MasterScoreboardHook(factory.deploy(hookCode, keccak256("hook")));
        assertEq(address(hook), predictedHook);
        assertEq(factory.deploy(artCode, keccak256("art")), art);
        assertEq(factory.deploy(soundCode, keccak256("sound")), sound);
        assertEq(address(guild.scoreboardHook()), address(hook));
        assertEq(guild.authority(), AUTHORITY);
        assertNotEq(guild.authority(), address(factory));
        assertEq(hook.collectionAuthority(), AUTHORITY);
        assertEq(MasterCountNFT(address(hook.masterNFT())).scoreboard(), address(hook));
        assertTrue(hook.registeredCollection(art));
        assertTrue(hook.registeredCollection(sound));
    }

    function test_InvalidConstructorArgumentsFail() public {
        MockArtRung art = new MockArtRung();
        vm.expectRevert(abi.encodeWithSelector(HouseCollections.InvalidCollection.selector, address(0)));
        new MasterScoreboardHook(address(0), address(art));
        vm.expectRevert(abi.encodeWithSelector(HouseCollections.AlreadyRegistered.selector, address(art)));
        new MasterScoreboardHook(address(art), address(art));
        vm.expectRevert(GuildCaspr12K.ZeroAddress.selector);
        new GuildCaspr12K(address(0), AUTHORITY);
        vm.expectRevert(GuildCaspr12K.ZeroAddress.selector);
        new GuildCaspr12K(address(art), address(0));
        vm.expectRevert(MasterCountNFT.InvalidScoreboard.selector);
        new MasterCountNFT(address(0));
    }

    function _predict(address factory, bytes32 salt, bytes memory code) private pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked(hex"ff", factory, salt, keccak256(code))))));
    }

    /// @dev Same reachable-opcode interpretation as the supplied protected deployment floor.
    function _checkRuntime(address application) private view {
        bytes memory code = application.code;
        assertGt(code.length, 0);
        assertLe(code.length, 24_576);
        bool reachable = true;
        for (uint256 i; i < code.length; ++i) {
            uint8 opcode = uint8(code[i]);
            if (opcode == 0x5b) reachable = true;
            if (opcode >= 0x60 && opcode <= 0x7f) {
                i += opcode - 0x5f;
                continue;
            }
            if (reachable) assertTrue(opcode != 0xf4 && opcode != 0xf2 && opcode != 0xff);
            if (
                opcode == 0x00 || opcode == 0x56 || opcode == 0xf3 || opcode == 0xfd || opcode == 0xfe || opcode == 0xff
            ) {
                reachable = false;
            }
        }
    }
}
