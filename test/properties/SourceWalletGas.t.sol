// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {WalletGas} from "./WalletGas.sol";
import {ScoreTestBase} from "../helpers/ScoreTestBase.sol";
import {HouseCollections} from "../../src/HouseCollections.sol";
import {MockRung} from "../../src/mocks/MockRungs.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @dev A source whose ERC-165 answer needs most of the 30,000 gas ERC-165 allows a query.
contract HeavySource is MockRung {
    constructor() ERC721("Heavy", "HEAVY") {}

    function supportsInterface(bytes4 id) public view override returns (bool) {
        uint256 start = gasleft();
        while (start - gasleft() < 24_000) {}
        return super.supportsInterface(id);
    }
}

/// @dev A contract player. It catches nothing itself, but its receipt callback writes and calls.
contract WorkingPlayer is IERC721Receiver {
    event Counted(address indexed collection, uint256 id, uint256 seen);

    uint256 public seen;

    function onERC721Received(address, address, uint256 id, bytes calldata) external returns (bytes4) {
        emit Counted(msg.sender, id, ++seen);
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @notice The remaining calls that forward a fixed amount of gas or catch a failed call: the ERC-165
///         queries (30,000 gas each) and the try/catch around an ERC-721 receiver.
contract SourceWalletGasTest is WalletGas, ScoreTestBase {
    function test_walletGas_RegisterCollection() public {
        HeavySource heavy = new HeavySource();
        bytes memory certificate = _sign(hook.collectionDigest(address(heavy)));
        assertSameAtWalletGas(
            bob, address(hook), abi.encodeCall(hook.registerCollection, (address(heavy), certificate))
        );
        vm.prank(bob);
        hook.registerCollection(address(heavy), certificate);
        assertTrue(hook.registeredCollection(address(heavy)));
    }

    function test_walletGas_MintFromASourceWithACostlyInterfaceQuery() public {
        HeavySource heavy = new HeavySource();
        hook.registerCollection(address(heavy), _sign(hook.collectionDigest(address(heavy))));
        HouseCollections.ScoreAuthorization memory a = _prepare(alice, heavy, 7);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        assertSameAtWalletGas(
            alice, address(hook), abi.encodeCall(hook.scoreboardMintWithSig, (a, POINTER, certificate))
        );
        assertEq(_mint(a, false), 1);
    }

    function test_walletGas_MintsToAContractPlayer() public {
        address player = address(new WorkingPlayer());
        assertSameAtWalletGas(player, address(art), abi.encodeCall(art.mint, ()));
        HouseCollections.ScoreAuthorization memory a = _prepare(player, art, 7);
        assertEq(WorkingPlayer(player).seen(), 1);
        bytes memory certificate = _sign(hook.scoreDigest(a));
        assertSameAtWalletGas(
            player, address(hook), abi.encodeCall(hook.scoreboardMintWithSig, (a, POINTER, certificate))
        );
        hook.attestScore(a, certificate);
        assertSameAtWalletGas(player, address(hook), abi.encodeCall(hook.scoreboardMint, (a, POINTER)));
        assertEq(_mint(a, true), 1);
        assertEq(WorkingPlayer(player).seen(), 2);
        assertEq(hook.ownerOf(1), player);
    }

    /// @dev At every limit below the lowest that passes, a costly query must revert, never half-work.
    /// forge-config: default.fuzz.runs = 256
    function testFuzz_AnyGasLimitRegistersOrReverts(uint256 limit) public {
        HeavySource heavy = new HeavySource();
        bytes memory data =
            abi.encodeCall(hook.registerCollection, (address(heavy), _sign(hook.collectionDigest(address(heavy)))));
        (bool ok,) = address(hook).call{gas: bound(limit, 0, 250_000)}(data);
        assertEq(hook.registeredCollection(address(heavy)), ok);
    }
}
