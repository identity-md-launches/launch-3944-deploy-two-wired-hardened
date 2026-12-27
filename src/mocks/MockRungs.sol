// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @notice Open sources for the Sepolia exercise only, in a fixed, small quantity.
/// @dev Both mocks stay registered for the life of the hook. The limit keeps their combined draw
///      on the 100,000 receipts at 7,000 while leaving room for the over-capacity exercise.
abstract contract MockRung is ERC721 {
    error MockSupplyExhausted();

    uint256 public constant MOCK_SUPPLY_LIMIT = 3_500;
    uint256 public totalSupply;

    function mint() external returns (uint256 tokenId) {
        if (totalSupply == MOCK_SUPPLY_LIMIT) revert MockSupplyExhausted();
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
