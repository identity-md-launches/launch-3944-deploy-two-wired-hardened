// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice One slot per wallet. Higher scores win, then the earlier receipt for that score.
abstract contract TopScorers {
    uint256 public constant TOP_SCORER_CAP = 3_000;

    event PersonalBest(address indexed player, uint256 indexed receiptId, uint256 score);
    event QualificationChanged(address indexed player, bool qualified);

    mapping(address player => uint256) public bestScore;
    mapping(address player => uint256) public bestReceiptId;
    uint256 public qualifiedCount;

    // Indexed min-heap. Slot 1 is the weakest leader. Slot 0 means unqualified.
    address[TOP_SCORER_CAP + 1] private _heap;
    mapping(address player => uint256) private _slot;

    function isQualifiedTopScorer(address player) public view returns (bool) {
        return _slot[player] != 0;
    }

    /// @notice Score a new entrant must strictly beat at capacity. Check qualifiedCount for vacancies.
    function liveCutoff() public view returns (uint256) {
        return qualifiedCount == TOP_SCORER_CAP ? bestScore[_heap[1]] : 0;
    }

    /// @notice Enumerate heap slots 1 through qualifiedCount. Only the root has a defined rank.
    function leaderAt(uint256 slot) external view returns (address) {
        return _heap[slot];
    }

    function _recordScore(address player, uint256 score, uint256 receiptId) internal {
        if (bestReceiptId[player] != 0 && score <= bestScore[player]) return;
        bestScore[player] = score;
        bestReceiptId[player] = receiptId;
        emit PersonalBest(player, receiptId, score);

        uint256 slot = _slot[player];
        if (slot != 0) {
            // A seated player's score can only improve.
            _siftDown(player, slot);
            return;
        }

        if (qualifiedCount < TOP_SCORER_CAP) {
            _siftUp(player, ++qualifiedCount);
        } else {
            address displaced = _heap[1];
            // A new receipt always loses a tie against an existing one.
            if (score <= bestScore[displaced]) return;
            delete _slot[displaced];
            emit QualificationChanged(displaced, false);
            _siftDown(player, 1);
        }
        emit QualificationChanged(player, true);
    }

    function _weaker(address a, address b) private view returns (bool) {
        uint256 left = bestScore[a];
        uint256 right = bestScore[b];
        return left < right || (left == right && bestReceiptId[a] > bestReceiptId[b]);
    }

    function _place(address player, uint256 slot) private {
        _heap[slot] = player;
        _slot[player] = slot;
    }

    function _siftUp(address player, uint256 slot) private {
        while (slot > 1) {
            uint256 parent = slot / 2;
            address incumbent = _heap[parent];
            if (!_weaker(player, incumbent)) break;
            _place(incumbent, slot);
            slot = parent;
        }
        _place(player, slot);
    }

    function _siftDown(address player, uint256 slot) private {
        uint256 child = slot * 2;
        while (child <= qualifiedCount) {
            if (child < qualifiedCount && _weaker(_heap[child + 1], _heap[child])) ++child;
            address weakest = _heap[child];
            if (!_weaker(weakest, player)) break;
            _place(weakest, slot);
            slot = child;
            child = slot * 2;
        }
        _place(player, slot);
    }
}
