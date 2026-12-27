// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @notice Open, free sources for the Sepolia exercise only.
/// @dev Both mocks stay registered for the life of the hook. They have no supply limit: a limit on an
///      open mint would let one caller take every source and close the scoreboard to everyone else.
///      A source token alone grants nothing. Each receipt also needs the authority's certificate, and
///      the hook's counter enforces the 100,000 receipt cap.
abstract contract MockRung is ERC721 {
    /// @notice Tokens minted. Token ids are 1 to totalSupply, in mint order.
    uint256 public totalSupply;

    /// @notice Mint the next token to the caller. Free, open to everyone, any number of times.
    function mint() external returns (uint256 tokenId) {
        tokenId = ++totalSupply;
        _safeMint(msg.sender, tokenId);
    }
}

contract MockArtRung is MockRung {
    constructor() ERC721("Mock Plane Art", "MART") {}
}

contract MockSoundRung is MockRung {
    constructor() ERC721("Mock Plane Sound", "MSOUND") {}
}
