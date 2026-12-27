// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {MockRung} from "../../src/mocks/MockRungs.sol";

/// @dev The two registered sources are open and free. No caller may be able to close them to others.
contract MockRungsTest is ScoreTestBase {
    /// @dev The per-collection quantity that used to end minting for everybody.
    uint256 private constant FORMER_LIMIT = 3500;

    address private hoarder;

    function setUp() public override {
        super.setUp();
        hoarder = makeAddr("source hoarder");
    }

    function _hoard(MockRung source, uint256 count) private {
        vm.startPrank(hoarder);
        for (uint256 i; i < count; ++i) {
            source.mint();
        }
        vm.stopPrank();
    }

    function test_IdsAreSequentialPerCollectionAndBelongToTheCaller() public {
        vm.prank(alice);
        assertEq(art.mint(), 1);
        vm.prank(bob);
        assertEq(art.mint(), 2);
        vm.prank(bob);
        assertEq(sound.mint(), 1);
        assertEq(art.ownerOf(1), alice);
        assertEq(art.ownerOf(2), bob);
        assertEq(sound.ownerOf(1), bob);
        assertEq(art.totalSupply(), 2);
        assertEq(sound.totalSupply(), 1);
        assertEq(art.balanceOf(bob), 1);
    }

    function test_OneCallerCannotCloseEitherSourceToOtherPlayers() public {
        _hoard(art, FORMER_LIMIT);
        _hoard(sound, FORMER_LIMIT);
        assertEq(art.balanceOf(hoarder), FORMER_LIMIT);
        assertEq(sound.balanceOf(hoarder), FORMER_LIMIT);

        // One-transaction path from the first source.
        HouseCollections.ScoreAuthorization memory first = _prepare(alice, art, 1000);
        assertEq(first.sourceTokenId, FORMER_LIMIT + 1);
        assertEq(art.ownerOf(first.sourceTokenId), alice);
        uint256 receipt = _mint(first, true);
        assertEq(hook.ownerOf(receipt), alice);

        // Two-transaction path from the second source.
        HouseCollections.ScoreAuthorization memory second = _prepare(bob, sound, 900);
        assertEq(second.sourceTokenId, FORMER_LIMIT + 1);
        receipt = _mint(second, false);
        assertEq(hook.ownerOf(receipt), bob);

        // Both players reach the Guild's GAME_LEADERS cohort through the real hook.
        assertTrue(hook.isQualifiedTopScorer(alice));
        assertTrue(hook.isQualifiedTopScorer(bob));
        vm.prank(alice);
        uint256 badge = guild.mintGameLeader();
        assertEq(guild.ownerOf(badge), alice);
        vm.prank(bob);
        badge = guild.mintGameLeader();
        assertEq(guild.ownerOf(badge), bob);
    }

    function test_HoardedSourcesGrantNothingWithoutACertificate() public {
        _hoard(art, 8);
        assertFalse(hook.isQualifiedTopScorer(hoarder));
        vm.prank(hoarder);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, hoarder));
        guild.mintGameLeader();

        // A certificate issued to another player cannot be spent on the hoarder's token.
        HouseCollections.ScoreAuthorization memory authorization = _prepare(alice, art, 1000);
        authorization.sourceTokenId = 7;
        bytes memory certificate = _sign(hook.scoreDigest(authorization));
        vm.prank(alice);
        vm.expectRevert(HouseCollections.NotSourceOwner.selector);
        hook.scoreboardMintWithSig(authorization, POINTER, certificate);

        // Nor can the hoarder spend that certificate itself.
        vm.prank(hoarder);
        vm.expectRevert();
        hook.scoreboardMintWithSig(authorization, POINTER, certificate);
        assertEq(hook.balanceOf(hoarder), 0);
    }
}
