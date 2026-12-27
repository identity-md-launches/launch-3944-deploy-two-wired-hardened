// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

uint256 constant RECEIPT_LIMIT = 100_000;

interface IMasterCounter {
    function masterCount() external view returns (uint256);
    function incrementCount() external returns (uint256);
}

/// @notice Sequence for the MCOUNT NFTs issued by one immutable scoreboard.
/// @dev The hook creates this counter itself. There is no public binding step.
contract MasterCountNFT is IMasterCounter {
    error InvalidScoreboard();
    error OnlyScoreboard();
    error SupplyExhausted();

    event CountIncremented(uint256 indexed receiptId);

    address public immutable scoreboard;
    uint256 public override masterCount;

    constructor(address scoreboard_) {
        if (scoreboard_ == address(0)) revert InvalidScoreboard();
        scoreboard = scoreboard_;
    }

    function incrementCount() external override returns (uint256 receiptId) {
        if (msg.sender != scoreboard) revert OnlyScoreboard();
        if (masterCount == RECEIPT_LIMIT) revert SupplyExhausted();
        receiptId = ++masterCount;
        emit CountIncremented(receiptId);
    }
}
