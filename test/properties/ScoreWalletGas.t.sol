// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {WalletGas} from "./WalletGas.sol";
import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";

contract ScoreWalletGasTest is WalletGas, ScoreTestBase {
    function test_OneTransactionMintDoesSameWorkAtMinimumSuccessfulGas() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, art, 50);
        bytes memory signature = _sign(hook.scoreDigest(a));
        assertSameAtWalletGas(alice, address(hook), abi.encodeCall(hook.scoreboardMintWithSig, (a, POINTER, signature)));
        _mint(a, true);
        assertEq(hook.totalSupply(), 1);
        assertTrue(hook.isQualifiedTopScorer(alice));
    }

    function test_AttestationAndSecondTransactionDoSameWorkAtMinimumSuccessfulGas() public {
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, sound, 50);
        bytes memory signature = _sign(hook.scoreDigest(a));
        assertSameAtWalletGas(bob, address(hook), abi.encodeCall(hook.attestScore, (a, signature)));
        hook.attestScore(a, signature);
        assertSameAtWalletGas(alice, address(hook), abi.encodeCall(hook.scoreboardMint, (a, POINTER)));
        vm.prank(alice);
        hook.scoreboardMint(a, POINTER);
        assertEq(hook.totalSupply(), 1);
        assertSameAtWalletGas(alice, address(guild), abi.encodeCall(guild.mintGameLeader, ()));
    }
}
