// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title ERC-4906: Metadata Update Extension
/// @dev Events only. The ERC declares this `is IERC165, IERC721`; those bases are left to the
///      implementing token so that it needs no extra override lists. The ERC fixes the ERC-165
///      identifier at 0x49064906. `type(IERC4906).interfaceId` is zero, because the interface has
///      no function, so implementations must return true for the literal bytes4(0x49064906).
interface IERC4906 {
    /// @notice Emitted when the metadata of one token changes.
    event MetadataUpdate(uint256 _tokenId);

    /// @notice Emitted when the metadata of a consecutive range of tokens changes.
    event BatchMetadataUpdate(uint256 _fromTokenId, uint256 _toTokenId);
}
