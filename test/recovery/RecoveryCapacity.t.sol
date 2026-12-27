// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";

/// @notice Large holdings and simultaneous recoveries.
contract RecoveryCapacityTest is ScoreTestBase {
    /// @dev The most gas one transaction may carry (EIP-7825), less its base and calldata cost.
    uint256 private constant TX_GAS = 16_777_216 - 21_000 - 200 * 32 * 16;

    address private g1 = makeAddr("guardian one");
    address private g2 = makeAddr("guardian two");
    address private g3 = makeAddr("guardian three");

    function _schedule(address wallet, address to) private {
        vm.prank(wallet);
        guild.setGuardians([g1, g2, g3]);
        vm.prank(g1);
        guild.initiateOrApproveRecovery(wallet, to);
        vm.prank(g2);
        guild.initiateOrApproveRecovery(wallet, to);
    }

    function fill(uint256 count) external {
        vm.startPrank(alice);
        for (uint256 i; i < count; ++i) {
            guild.lockAsBadge(guild.mintProofHouse());
        }
        vm.stopPrank();
    }

    function _range(uint256 from, uint256 count) private pure returns (uint256[] memory ids) {
        ids = new uint256[](count);
        for (uint256 i; i < count; ++i) {
            ids[i] = from + i;
        }
    }

    /// @dev One window empties a wallet of 600 locked badges in transactions of 200.
    function test_LargeLockedHoldingFitsInOrdinaryTransactions() public {
        this.fill(600);
        _schedule(alice, bob);
        skip(2 days);
        for (uint256 i; i < 3; ++i) {
            uint256[] memory ids = _range(1 + 200 * i, 200);
            vm.prank(bob);
            if (i < 2) guild.executeBadgeRecoveryBatch{gas: TX_GAS}(alice, ids);
            else guild.executeBadgeRecovery{gas: TX_GAS}(alice, ids);
        }
        assertEq(guild.balanceOf(alice), 0);
        assertEq(guild.balanceOf(bob), 600);
        assertEq(guild.cohortLockedCount(Guild.Cohort.PROOF_HOUSE), 600);
        assertTrue(guild.locked(600));
        uint256[] memory again = _range(1, 1);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, alice));
        guild.executeBadgeRecoveryBatch(alice, again);
    }

    /// @dev Two wallets that name each other swap holdings, and neither window leaks into the other.
    function test_RecoveriesTowardsEachOtherStayIndependent() public {
        vm.prank(alice);
        guild.mintProofHouse();
        _schedule(alice, bob);
        vm.prank(bob);
        guild.mintProofHouse();
        skip(1 days);
        _schedule(bob, alice);
        skip(1 days);
        vm.prank(bob);
        guild.executeBadgeRecovery(alice, _range(1, 1));
        uint256 readyAt = vm.getBlockTimestamp() + 1 days;
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryNotReady.selector, readyAt));
        guild.executeBadgeRecovery(bob, _range(1, 2));
        skip(1 days);
        // Both ids are within bob's own, later snapshot, including the badge just recovered from alice.
        vm.prank(alice);
        guild.executeBadgeRecovery(bob, _range(1, 2));
        assertEq(guild.balanceOf(alice), 2);
        assertEq(guild.epoch(alice), 2);
        assertEq(guild.epoch(bob), 2);
    }
}
