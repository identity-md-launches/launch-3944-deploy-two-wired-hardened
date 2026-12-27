// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";

/// @notice Anchor whose answer the tests switch.
contract FuzzAnchor is IExternalBadgeAnchor {
    bool public allowed;

    function setAllowed(bool allowed_) external {
        allowed = allowed_;
    }

    function canUnlock(address, uint256, address) external view returns (bool) {
        return allowed;
    }
}
