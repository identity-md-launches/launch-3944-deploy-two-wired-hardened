// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";

/// @title CasprFaces
/// @notice The nine single CASPr hexagons (Baake, Gaehler, Mazac, Sadun, arXiv:2411.15503), exact.
///
/// Every vertex is an integer 4-tuple (a, b, c, d) over the basis (1, xi, sqrt15, xi*sqrt15), copied
/// digit for digit and in order from `faces.<name>.points` of test/fixtures/CASPr.shape.json
/// (sha256 39255b810b98a6aeeefaf98e51615009606ddd8eaf4fb006da6aa4370b0d38c6). The tuples are the
/// geometry; the projection below only draws them.
///
/// Projection. xi is the unit complex number at angle pi/3, so xi = 1/2 + i*sqrt3/2 and
///
///     2*Re = (2a + b) + (2c + d)*sqrt15
///     2*Im = b*sqrt3 + d*sqrt45
///
/// - Scale: 1 lattice unit = 1000 SVG user units.
/// - Orientation: SVG's y axis points down, so y = -1000*Im. Faces look as they do with y up and are
///   never mirrored.
/// - Arithmetic: sqrt3, sqrt15 and sqrt45 are integers scaled by 1e18 and rounded down.
/// - Rounding: one division at the end, to the nearest integer, ties away from zero. No irrational
///   coordinate of the 54 vertices is within 0.008 units of a tie, and the truncated roots shift a
///   coordinate by less than 1e-13 units, so every drawn integer is the correctly rounded true value.
///
/// @dev Faces are indexed 0..8: Gamma, Delta, Theta, Lambda, Xi, Pi, Sigma, Phi, Psi. All functions
///      are internal and pure and revert with {InvalidFace} above 8.
library CasprFaces {
    /// @notice `face` is not one of the nine faces 0..8.
    error InvalidFace(uint8 face);

    /// @notice Number of faces.
    uint8 internal constant FACE_COUNT = 9;

    /// @notice SVG user units per lattice unit.
    int256 internal constant UNITS = 1000;

    /// @notice floor(sqrt(3) * 1e18).
    int256 internal constant SQRT3 = 1_732050807568877293;

    /// @notice floor(sqrt(15) * 1e18).
    int256 internal constant SQRT15 = 3_872983346207416885;

    /// @notice floor(sqrt(45) * 1e18).
    int256 internal constant SQRT45 = 6_708203932499369089;

    /// @dev Turns twice a coordinate, scaled by 1e18, into user units.
    int256 private constant DIVISOR = 2e18 / UNITS;

    /// @dev Side of the square viewBox. The widest face spans 21211 units, so all nine are drawn at
    ///      one scale and keep a margin.
    int256 private constant VIEW = 24000;

    // Each face packs its 24 coordinates as int8 in two's complement: one hex group per vertex, one
    // byte per coordinate. The comment above each constant is the same data in decimal.
    // (0,0,0,0) (4,-2,1,-1) (6,0,2,-1) (0,6,1,1) (-3,3,-2,1) (-2,1,-1,0)
    bytes24 private constant GAMMA = hex"00000000" hex"04fe01ff" hex"060002ff" hex"00060101" hex"fd03fe01" hex"fe01ff00";
    // (0,0,0,0) (6,0,2,-1) (5,2,1,0) (1,7,0,1) (-3,9,-1,2) (-3,3,-2,1)
    bytes24 private constant DELTA = hex"00000000" hex"060002ff" hex"05020100" hex"01070001" hex"fd09ff02" hex"fd03fe01";
    // (0,0,0,0) (6,0,2,-1) (5,2,1,0) (-3,9,-1,2) (-4,8,-1,1) (-2,1,-1,0)
    bytes24 private constant THETA = hex"00000000" hex"060002ff" hex"05020100" hex"fd09ff02" hex"fc08ff01" hex"fe01ff00";
    // (0,0,0,0) (6,0,2,-1) (5,2,1,0) (1,7,0,1) (-3,9,-1,2) (-2,1,-1,0)
    bytes24 private constant LAMBDA = hex"00000000" hex"060002ff" hex"05020100" hex"01070001" hex"fd09ff02"
        hex"fe01ff00";
    // (0,0,0,0) (4,-2,1,-1) (5,2,1,0) (-3,9,-1,2) (-4,8,-1,1) (-2,1,-1,0)
    bytes24 private constant XI = hex"00000000" hex"04fe01ff" hex"05020100" hex"fd09ff02" hex"fc08ff01" hex"fe01ff00";
    // (0,0,0,0) (4,-2,1,-1) (5,2,1,0) (1,7,0,1) (-3,9,-1,2) (-2,1,-1,0)
    bytes24 private constant PI = hex"00000000" hex"04fe01ff" hex"05020100" hex"01070001" hex"fd09ff02" hex"fe01ff00";
    // (0,0,0,0) (3,0,1,1) (2,2,0,2) (-2,7,-1,3) (-6,9,-2,4) (-6,3,-3,3)
    bytes24 private constant SIGMA = hex"00000000" hex"03000101" hex"02020002" hex"fe07ff03" hex"fa09fe04" hex"fa03fd03";
    // (0,0,0,0) (6,0,2,-1) (5,2,1,0) (1,7,0,1) (-4,8,-1,1) (-2,1,-1,0)
    bytes24 private constant PHI = hex"00000000" hex"060002ff" hex"05020100" hex"01070001" hex"fc08ff01" hex"fe01ff00";
    // (0,0,0,0) (4,-2,1,-1) (5,2,1,0) (1,7,0,1) (-4,8,-1,1) (-2,1,-1,0)
    bytes24 private constant PSI = hex"00000000" hex"04fe01ff" hex"05020100" hex"01070001" hex"fc08ff01" hex"fe01ff00";

    /// @notice The Greek letter naming `face`, in ASCII.
    function faceName(uint8 face) internal pure returns (string memory) {
        if (face == 0) return "Gamma";
        if (face == 1) return "Delta";
        if (face == 2) return "Theta";
        if (face == 3) return "Lambda";
        if (face == 4) return "Xi";
        if (face == 5) return "Pi";
        if (face == 6) return "Sigma";
        if (face == 7) return "Phi";
        if (face == 8) return "Psi";
        revert InvalidFace(face);
    }

    /// @notice The six exact vertices of `face`, each (a, b, c, d) over (1, xi, sqrt15, xi*sqrt15).
    function vertices(uint8 face) internal pure returns (int16[4][6] memory points) {
        bytes24 packed = _packed(face);
        for (uint256 i; i < 6; ++i) {
            for (uint256 j; j < 4; ++j) {
                points[i][j] = int8(uint8(packed[4 * i + j]));
            }
        }
    }

    /// @notice The projected vertices as the value of an SVG `points` attribute: "x,y x,y ...".
    function polygonPoints(uint8 face) internal pure returns (string memory) {
        return _join(_project(vertices(face)));
    }

    /// @notice A complete SVG document drawing the single hexagon `face`.
    /// @dev The polygon's `data-tuples` attribute holds the six exact tuples as "a,b,c,d", separated
    ///      by ";". The document is ASCII without double quotes, "#" or "%". The square viewBox is
    ///      centred on the face's bounding box.
    function svg(uint8 face) internal pure returns (string memory) {
        int16[4][6] memory points = vertices(face);
        int256[2][6] memory drawn = _project(points);

        return string.concat(
            "<svg xmlns='http://www.w3.org/2000/svg' viewBox='",
            _viewBox(drawn),
            "'><title>CASPr ",
            faceName(face),
            "</title><desc>data-tuples: exact vertices a,b,c,d over (1, xi, sqrt15, xi*sqrt15), xi at pi/3",
            "</desc><polygon data-tuples='",
            _tuples(points),
            "' points='",
            _join(drawn),
            "' fill='gold' stroke='black' stroke-width='300' stroke-linejoin='round'/></svg>"
        );
    }

    function _packed(uint8 face) private pure returns (bytes24) {
        if (face == 0) return GAMMA;
        if (face == 1) return DELTA;
        if (face == 2) return THETA;
        if (face == 3) return LAMBDA;
        if (face == 4) return XI;
        if (face == 5) return PI;
        if (face == 6) return SIGMA;
        if (face == 7) return PHI;
        if (face == 8) return PSI;
        revert InvalidFace(face);
    }

    /// @dev Exact tuples to SVG user units; scale and rounding as stated on the library.
    function _project(int16[4][6] memory points) private pure returns (int256[2][6] memory drawn) {
        for (uint256 i; i < 6; ++i) {
            int256 a = points[i][0];
            int256 b = points[i][1];
            int256 c = points[i][2];
            int256 d = points[i][3];
            drawn[i][0] = _round((2 * a + b) * 1e18 + (2 * c + d) * SQRT15);
            drawn[i][1] = _round(-(b * SQRT3 + d * SQRT45));
        }
    }

    /// @dev value / DIVISOR to the nearest integer, ties away from zero.
    function _round(int256 value) private pure returns (int256) {
        return (value < 0 ? value - DIVISOR / 2 : value + DIVISOR / 2) / DIVISOR;
    }

    function _viewBox(int256[2][6] memory drawn) private pure returns (string memory) {
        return string.concat(_viewStart(drawn, 0), " ", _viewStart(drawn, 1), " ", _str(VIEW), " ", _str(VIEW));
    }

    /// @dev Start of the viewBox on one axis (0 = x, 1 = y) that centres the face on that axis.
    function _viewStart(int256[2][6] memory drawn, uint256 axis) private pure returns (string memory) {
        int256 low = drawn[0][axis];
        int256 high = low;
        for (uint256 i = 1; i < 6; ++i) {
            int256 value = drawn[i][axis];
            if (value < low) low = value;
            if (value > high) high = value;
        }
        return _str((low + high - VIEW) / 2);
    }

    function _join(int256[2][6] memory drawn) private pure returns (string memory out) {
        for (uint256 i; i < 6; ++i) {
            out = string.concat(out, i == 0 ? "" : " ", _str(drawn[i][0]), ",", _str(drawn[i][1]));
        }
    }

    function _tuples(int16[4][6] memory points) private pure returns (string memory out) {
        for (uint256 i; i < 6; ++i) {
            for (uint256 j; j < 4; ++j) {
                out = string.concat(out, j != 0 ? "," : i == 0 ? "" : ";", _str(points[i][j]));
            }
        }
    }

    function _str(int256 value) private pure returns (string memory) {
        return Strings.toStringSigned(value);
    }
}
