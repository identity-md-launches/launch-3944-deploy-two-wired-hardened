// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TopScorers} from "../../src/TopScorers.sol";

/// @dev The launched ranking code with receipts numbered as the scoreboard numbers them.
contract Board is TopScorers {
    uint256 public receipts;

    function record(address player, uint256 score) external {
        _recordScore(player, score, ++receipts);
    }

    /// @dev Every seat holds a qualified player who is stronger than the seat above it. One call,
    ///      because walking 3,000 seats from the test takes 9,000.
    function seats() external view returns (uint256[] memory seated, bool ordered) {
        seated = new uint256[](qualifiedCount);
        ordered = true;
        for (uint256 slot = 1; slot <= seated.length; ++slot) {
            address player = this.leaderAt(slot);
            seated[slot - 1] = uint160(player);
            if (!isQualifiedTopScorer(player)) ordered = false;
            if (slot == 1) continue;
            address above = address(uint160(seated[slot / 2 - 1]));
            if (bestScore[above] > bestScore[player]) ordered = false;
            if (bestScore[above] == bestScore[player] && bestReceiptId[above] < bestReceiptId[player]) ordered = false;
        }
    }
}

/// @notice A full board: 2,990 players far ahead, and twenty contenders for the last ten seats.
contract RankingHandler is Test {
    uint256 public constant CONTENDERS = 20;
    uint256 public constant SEATS = 10;
    uint256 private constant LEADERS = 2990;

    Board private immutable board;
    uint256[CONTENDERS] private bests;
    uint256[CONTENDERS] private firsts;
    uint256 private plays;
    uint256 public highestCutoff;

    constructor(Board board_) {
        board = board_;
    }

    function contender(uint256 seed) public pure returns (address) {
        return address(uint160(0xC0000 + seed % CONTENDERS));
    }

    /// @dev Few distinct scores, so ties, displacement and re-entry are all frequent.
    ///      Five runs a call: forge copies the whole 3,000-seat board for each call it makes.
    function play(uint256[5] calldata who, uint256[5] calldata score) external {
        for (uint256 i; i < 5; ++i) {
            _play(who[i], score[i]);
            check();
        }
    }

    function _play(uint256 who, uint256 score) private {
        address player = contender(who);
        score = bound(score, 0, 12);
        board.record(player, score);
        uint256 index = who % CONTENDERS;
        uint256 id = LEADERS + ++plays;
        if (firsts[index] == 0 || score > bests[index]) {
            bests[index] = score;
            firsts[index] = id;
        }
        uint256 cutoff = board.liveCutoff();
        assertGe(cutoff, highestCutoff, "the cutoff fell");
        highestCutoff = cutoff;
    }

    /// @dev Ranks by counting who is ahead: a better best score, or the same one reached earlier.
    function check() public view {
        uint256[CONTENDERS] memory best = bests;
        uint256[CONTENDERS] memory first = firsts;
        uint256 seated;
        uint256 lowest = type(uint256).max;
        for (uint256 i; i < CONTENDERS; ++i) {
            address player = contender(i);
            assertEq(board.bestScore(player), best[i], "best score");
            assertEq(board.bestReceiptId(player), first[i], "best receipt");
            uint256 ahead;
            for (uint256 j; j < CONTENDERS; ++j) {
                if (first[j] == 0 || j == i) continue;
                if (best[j] > best[i] || (best[j] == best[i] && first[j] < first[i])) ++ahead;
            }
            bool expected = first[i] != 0 && ahead < SEATS;
            assertEq(board.isQualifiedTopScorer(player), expected, "wrong player seated");
            if (expected) {
                ++seated;
                if (best[i] < lowest) lowest = best[i];
            }
        }
        assertEq(board.qualifiedCount(), LEADERS + seated, "seat count");
        assertEq(board.liveCutoff(), seated == SEATS ? lowest : 0, "cutoff");
    }
}

contract RankingInvariantTest is Test {
    uint256 private constant LEADERS = 2990;

    Board private board;
    RankingHandler private handler;

    function setUp() public {
        board = new Board();
        this.seatLeaders();
        handler = new RankingHandler(board);
        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = handler.play.selector;
        targetSelector(FuzzSelector(address(handler), selectors));
        targetContract(address(handler));
    }

    function seatLeaders() external {
        for (uint256 i; i < LEADERS; ++i) {
            board.record(address(uint160(0x10000 + i)), 1000 + uint256(keccak256(abi.encode(i))) % 500);
        }
    }

    /// forge-config: default.invariant.runs = 48
    /// forge-config: default.invariant.depth = 16
    function invariant_ExactlyTheBestThreeThousandAreSeated() public view {
        handler.check();
    }

    function afterInvariant() external {
        _checkHeap(board);
    }

    /// @dev Below capacity everyone who played is seated, whatever the order of the scores.
    /// forge-config: default.fuzz.runs = 256
    function testFuzz_SmallBoardSeatsEveryoneInHeapOrder(uint256[40] memory scores, uint256 who) public {
        Board small = new Board();
        uint256 players;
        for (uint256 i; i < scores.length; ++i) {
            address player = address(uint160(1 + uint256(keccak256(abi.encode(who, i))) % 25));
            if (small.bestReceiptId(player) == 0) ++players;
            small.record(player, i % 3 == 0 ? scores[i] : scores[i] % 4);
            assertTrue(small.isQualifiedTopScorer(player));
            assertEq(small.qualifiedCount(), players);
            assertEq(small.liveCutoff(), 0);
        }
        _checkHeap(small);
        assertEq(small.leaderAt(0), address(0));
        assertEq(small.leaderAt(players + 1), address(0));
    }

    function test_ScoresAtTheExtremesOfTheType() public {
        Board small = new Board();
        address a = address(0xA);
        address b = address(0xB);
        small.record(a, type(uint256).max);
        small.record(b, type(uint256).max);
        // Equal scores: the later receipt is the weaker one.
        assertEq(small.leaderAt(1), b);
        small.record(a, 0);
        small.record(a, type(uint256).max);
        assertEq(small.bestReceiptId(a), 1);
        assertEq(small.bestScore(a), type(uint256).max);
        assertEq(small.leaderAt(1), b);
        assertEq(small.qualifiedCount(), 2);
    }

    function test_LeaderSlotPastTheCapacityReverts() public {
        vm.expectRevert();
        board.leaderAt(3001);
    }

    /// @dev The heap is ordered and nobody holds two seats.
    function _checkHeap(Board target) private {
        (uint256[] memory seated, bool ordered) = target.seats();
        assertTrue(ordered, "heap order");
        seated = vm.sort(seated);
        for (uint256 i = 1; i < seated.length; ++i) {
            if (seated[i] == seated[i - 1]) fail("a player holds two seats");
        }
    }
}
