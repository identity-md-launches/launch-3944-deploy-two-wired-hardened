// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {CasprFaces} from "../../src/lib/CasprFaces.sol";

/// @dev Gives the internal library functions a call boundary, so reverts and gas can be observed.
contract CasprFacesHarness {
    function faceName(uint8 face) external pure returns (string memory) {
        return CasprFaces.faceName(face);
    }

    function vertices(uint8 face) external pure returns (int16[4][6] memory) {
        return CasprFaces.vertices(face);
    }

    function polygonPoints(uint8 face) external pure returns (string memory) {
        return CasprFaces.polygonPoints(face);
    }

    function svg(uint8 face) external pure returns (string memory) {
        return CasprFaces.svg(face);
    }
}

contract CasprFacesTest is Test {
    string internal constant FIXTURE = "test/fixtures/CASPr.shape.json";
    bytes32 internal constant FIXTURE_SHA256 = 0x39255b810b98a6aeeefaf98e51615009606ddd8eaf4fb006da6aa4370b0d38c6;

    CasprFacesHarness internal faces;
    string internal json;
    string[9] internal names = ["Gamma", "Delta", "Theta", "Lambda", "Xi", "Pi", "Sigma", "Phi", "Psi"];

    function setUp() public {
        faces = new CasprFacesHarness();
        json = vm.readFile(FIXTURE);
    }

    function test_FixtureIsTheAgreedFile() public view {
        assertEq(sha256(bytes(json)), FIXTURE_SHA256);
        assertEq(abi.decode(vm.parseJson(json, ".angle"), (string)), "pi/3");

        string[] memory basis = abi.decode(vm.parseJson(json, ".basis"), (string[]));
        assertEq(basis.length, 4);
        assertEq(basis[0], "1");
        assertEq(basis[1], "xi");
        assertEq(basis[2], "sqrt15");
        assertEq(basis[3], "xi*sqrt15");

        assertEq(vm.parseJsonKeys(json, ".faces").length, names.length);
    }

    function test_FaceNamesAreInOrder() public view {
        assertEq(CasprFaces.FACE_COUNT, names.length);
        for (uint8 face; face < 9; ++face) {
            assertEq(faces.faceName(face), names[face]);
        }
    }

    function test_AllCoordinatesEqualTheFixture() public view {
        uint256 compared;
        for (uint8 face; face < 9; ++face) {
            string[][] memory expected = _fixturePoints(face);
            int16[4][6] memory actual = faces.vertices(face);
            assertEq(expected.length, 6);
            for (uint256 i; i < 6; ++i) {
                assertEq(expected[i].length, 4);
                for (uint256 j; j < 4; ++j) {
                    assertEq(int256(actual[i][j]), vm.parseInt(expected[i][j]), names[face]);
                    ++compared;
                }
            }
        }
        assertEq(compared, 9 * 6 * 4);
    }

    /// @dev Expected values were computed outside Solidity from the fixture, with 60-digit decimals.
    function test_ProjectionMatchesHighPrecisionValues() public view {
        string[9] memory expected = [
            "0,0 4936,5086 11809,3354 8809,-8550 -7309,-5952 -5373,-866",
            "0,0 11809,3354 9873,-1732 6436,-9416 1500,-14502 -7309,-5952",
            "0,0 11809,3354 9873,-1732 1500,-14502 -1936,-10282 -5373,-866",
            "0,0 11809,3354 9873,-1732 6436,-9416 1500,-14502 -5373,-866",
            "0,0 4936,5086 9873,-1732 1500,-14502 -1936,-10282 -5373,-866",
            "0,0 4936,5086 9873,-1732 6436,-9416 1500,-14502 -5373,-866",
            "0,0 8809,-3354 6873,-8440 3436,-16124 -1500,-21211 -10309,-12660",
            "0,0 11809,3354 9873,-1732 6436,-9416 -1936,-10282 -5373,-866",
            "0,0 4936,5086 9873,-1732 6436,-9416 -1936,-10282 -5373,-866"
        ];
        for (uint8 face; face < 9; ++face) {
            assertEq(faces.polygonPoints(face), expected[face], names[face]);
        }
    }

    function test_RootsAreRoundedDown() public pure {
        _assertFloorSqrt(CasprFaces.SQRT3, 3);
        _assertFloorSqrt(CasprFaces.SQRT15, 15);
        _assertFloorSqrt(CasprFaces.SQRT45, 45);
    }

    function test_SvgIsOneHexagonCarryingItsExactTuples() public view {
        for (uint8 face; face < 9; ++face) {
            string memory image = faces.svg(face);

            string[][] memory points = _fixturePoints(face);
            string memory tuples;
            for (uint256 i; i < 6; ++i) {
                string memory tuple =
                    string.concat(points[i][0], ",", points[i][1], ",", points[i][2], ",", points[i][3]);
                tuples = string.concat(tuples, i == 0 ? "" : ";", tuple);
            }

            assertEq(vm.indexOf(image, "<svg xmlns='http://www.w3.org/2000/svg' viewBox='"), 0);
            assertEq(vm.split(image, "</svg>").length, 2);
            assertEq(vm.split(image, "</svg>")[1], "");
            assertEq(vm.split(image, "<polygon ").length, 2);
            assertTrue(vm.contains(image, string.concat("<title>CASPr ", names[face], "</title>")));
            assertTrue(vm.contains(image, string.concat(" data-tuples='", tuples, "'")), names[face]);
            assertTrue(vm.contains(image, string.concat(" points='", faces.polygonPoints(face), "'")), names[face]);
        }
    }

    function test_SvgIsAsciiSafeToEmbed() public view {
        for (uint8 face; face < 9; ++face) {
            bytes memory image = bytes(faces.svg(face));
            for (uint256 i; i < image.length; ++i) {
                bytes1 char = image[i];
                assertTrue(char >= 0x20 && char < 0x7f);
                assertTrue(char != '"' && char != "\\" && char != "#" && char != "%");
            }
        }
    }

    function test_LogSvgGasPerFace() public {
        for (uint8 face; face < 9; ++face) {
            uint256 before = gasleft();
            faces.svg(face);
            uint256 used = before - gasleft();
            emit log_named_uint(string.concat("svg() gas ", names[face]), used);
            assertLt(used, 1_000_000);
        }
    }

    function testFuzz_RevertsAboveEight(uint8 face) public {
        face = uint8(bound(face, 9, type(uint8).max));
        bytes memory expected = abi.encodeWithSelector(CasprFaces.InvalidFace.selector, face);

        vm.expectRevert(expected);
        faces.faceName(face);
        vm.expectRevert(expected);
        faces.vertices(face);
        vm.expectRevert(expected);
        faces.polygonPoints(face);
        vm.expectRevert(expected);
        faces.svg(face);
    }

    function _fixturePoints(uint8 face) internal view returns (string[][] memory) {
        return abi.decode(vm.parseJson(json, string.concat(".faces.", names[face], ".points")), (string[][]));
    }

    function _assertFloorSqrt(int256 root, uint256 square) internal pure {
        uint256 low = uint256(root);
        assertLe(low * low, square * 1e36);
        assertGt((low + 1) * (low + 1), square * 1e36);
    }
}
