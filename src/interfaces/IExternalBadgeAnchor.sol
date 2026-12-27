// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IExternalBadgeAnchor
/// @notice External contract a holder may opt in to as the judge of when a badge can be unlocked.
interface IExternalBadgeAnchor {
    /// @notice Whether `caller` may now unlock `tokenId` of `collection`.
    function canUnlock(address collection, uint256 tokenId, address caller) external view returns (bool);
}
