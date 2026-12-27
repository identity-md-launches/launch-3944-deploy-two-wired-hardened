// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IScoreboardHook} from "../../src/interfaces/IScoreboardHook.sol";

/// @title QualificationStub
/// @notice Isolated Guild unit-test fixture. Never imported by src/ or the deployment script.
/// @dev Real-hook integration and invariant tests use ScoreboardHook with local test signatures.
contract QualificationStub is IScoreboardHook {
    /// @notice Emitted on every posted score.
    event MockScorePosted(address indexed account, uint256 score);

    /// @notice The last score each wallet posted.
    mapping(address account => uint256 score) public mockScoreOf;

    /// @inheritdoc IScoreboardHook
    mapping(address account => bool qualified) public isQualifiedTopScorer;

    /// @notice Post a mock score for the calling wallet and qualify it permanently.
    function postMockScore(uint256 score) external {
        mockScoreOf[msg.sender] = score;
        isQualifiedTopScorer[msg.sender] = true;
        emit MockScorePosted(msg.sender, score);
    }
}
