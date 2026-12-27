// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {MasterScoreboardHook} from "../src/MasterScoreboardHook.sol";
import {GuildCaspr12K} from "../src/GuildCaspr12K.sol";
import {MockArtRung, MockSoundRung} from "../src/mocks/MockRungs.sol";

/// @notice Keyless deployment rehearsal and constructor wiring for the launch service.
/// @dev No environment reads or broadcasting. IMD's deployment stage broadcasts after acceptance.
contract DeploySepolia is Script {
    error WrongChain();

    uint256 public constant SEPOLIA = 11_155_111;
    address public constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    function run()
        public
        returns (MockArtRung art, MockSoundRung sound, MasterScoreboardHook hook, GuildCaspr12K guild)
    {
        if (block.chainid != SEPOLIA) {
            revert WrongChain();
        }
        art = new MockArtRung();
        sound = new MockSoundRung();
        hook = new MasterScoreboardHook(address(art), address(sound));
        guild = new GuildCaspr12K(address(hook), AUTHORITY);
    }
}
