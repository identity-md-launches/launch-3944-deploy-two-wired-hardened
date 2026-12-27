// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title ERC-5192: Minimal Soulbound NFTs
/// @dev The ERC-165 identifier of this interface is 0xb45a3c0e.
interface IERC5192 {
    /// @notice Emitted when the locking status is changed to locked.
    /// @dev If a token is minted and the status is locked, this event should be emitted.
    /// @param tokenId The identifier for a token.
    event Locked(uint256 tokenId);

    /// @notice Emitted when the locking status is changed to unlocked.
    /// @dev If a token is minted and the status is unlocked, this event should be emitted.
    /// @param tokenId The identifier for a token.
    event Unlocked(uint256 tokenId);

    /// @notice Returns the locking status of a token.
    /// @dev Tokens assigned to the zero address are considered invalid, and queries about them throw.
    /// @param tokenId The identifier for a token.
    function locked(uint256 tokenId) external view returns (bool);
}
