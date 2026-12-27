// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ERC165Checker} from "@openzeppelin/contracts/utils/introspection/ERC165Checker.sol";

/// @notice Append-only house membership and direct-key score certificates.
/// @dev Version 2 deliberately invalidates the old certificates, which did not bind the pointer.
abstract contract HouseCollections is EIP712 {
    struct ScoreAuthorization {
        address player;
        uint8 level;
        uint256 score;
        bytes32 replayHash;
        bytes32 pointerHash;
        address sourceCollection;
        uint256 sourceTokenId;
        uint8 modeId;
        uint8 setId;
        uint256 nonce;
        uint256 deadline;
    }

    error InvalidAuthority();
    error InvalidCollection(address collection);
    error AlreadyRegistered(address collection);
    error UnregisteredCollection(address collection);
    error InvalidCertificate();
    error NotSourceOwner();
    error ScoreNotAttested();
    error InvalidPlayer();
    error InvalidLevel();
    error InvalidModeId();
    error InvalidSetId();
    error EmptyReplayHash();
    error SignatureExpired();
    error NonceAlreadyUsed();

    event CollectionRegistered(address indexed collection);
    event ScoreAttested(address indexed player, bytes32 indexed replayHash, bytes32 indexed digest);

    uint8 public constant MAX_LEVEL = 6;
    uint8 public constant MAX_MODE_ID = 9;
    uint8 public constant MAX_SET_ID = 43;

    bytes32 public constant COLLECTION_TYPEHASH = keccak256("HouseCollection(address collection)");
    bytes32 public constant SCORE_TYPEHASH = keccak256(
        "VerifiedScore(address player,uint8 level,uint256 score,bytes32 replayHash,bytes32 pointerHash,address sourceCollection,uint256 sourceTokenId,uint8 modeId,uint8 setId,uint256 nonce,uint256 deadline)"
    );

    address public immutable collectionAuthority;
    mapping(address collection => bool) public registeredCollection;
    mapping(address player => mapping(uint256 nonce => bool)) public nonceUsed;
    mapping(bytes32 digest => bool) private _attested;

    constructor(address authority, address first, address second) EIP712("Master Scoreboard Counter", "2") {
        if (authority == address(0)) revert InvalidAuthority();
        collectionAuthority = authority;
        // Predicted collection addresses are valid here. Interface and ownership checks happen at use.
        _register(first);
        _register(second);
    }

    function collectionDigest(address collection) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(COLLECTION_TYPEHASH, collection)));
    }

    /// @notice Anyone may relay the authority's permanent membership certificate, once per collection.
    function registerCollection(address collection, bytes calldata certificate) external {
        _requireSignature(collectionDigest(collection), certificate);
        _requireERC721(collection);
        _register(collection);
    }

    /// @notice EIP-712 digest; pointerHash must be keccak256 of the exact pointer bytes passed at mint.
    function scoreDigest(ScoreAuthorization calldata authorization) public view returns (bytes32) {
        return _hashTypedDataV4(keccak256(abi.encode(SCORE_TYPEHASH, authorization)));
    }

    function isScoreAttested(ScoreAuthorization calldata authorization) public view returns (bool) {
        return _attested[scoreDigest(authorization)];
    }

    /// @notice First transaction of the two-transaction flow. Anyone may relay; only player may mint.
    /// @dev Duplicate relays before redemption are idempotent. Attestation does not consume the nonce.
    function attestScore(ScoreAuthorization calldata authorization, bytes calldata certificate) external {
        _validateAuthorization(authorization);
        _attestScore(authorization, certificate);
    }

    function _attestScore(ScoreAuthorization calldata authorization, bytes calldata certificate) internal {
        bytes32 digest = scoreDigest(authorization);
        _requireSignature(digest, certificate);
        if (_attested[digest]) return;
        _attested[digest] = true;
        emit ScoreAttested(authorization.player, authorization.replayHash, digest);
    }

    function _requireAttested(ScoreAuthorization calldata authorization) internal view {
        if (!_attested[scoreDigest(authorization)]) revert ScoreNotAttested();
    }

    function _validateAuthorization(ScoreAuthorization calldata authorization) internal view {
        if (authorization.player == address(0)) revert InvalidPlayer();
        if (authorization.level == 0 || authorization.level > MAX_LEVEL) revert InvalidLevel();
        if (authorization.modeId == 0 || authorization.modeId > MAX_MODE_ID) revert InvalidModeId();
        if (authorization.setId == 0 || authorization.setId > MAX_SET_ID) revert InvalidSetId();
        if (authorization.replayHash == bytes32(0)) revert EmptyReplayHash();
        if (block.timestamp > authorization.deadline) revert SignatureExpired();
        if (nonceUsed[authorization.player][authorization.nonce]) revert NonceAlreadyUsed();
    }

    function _requireSignature(bytes32 digest, bytes calldata certificate) private view {
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, certificate);
        if (err != ECDSA.RecoverError.NoError || signer != collectionAuthority) revert InvalidCertificate();
    }

    function _register(address collection) private {
        if (collection == address(0) || collection == address(this)) revert InvalidCollection(collection);
        if (registeredCollection[collection]) revert AlreadyRegistered(collection);
        registeredCollection[collection] = true;
        emit CollectionRegistered(collection);
    }

    function _verifySource(address collection, uint256 tokenId) internal view {
        if (!registeredCollection[collection]) revert UnregisteredCollection(collection);
        _requireERC721(collection);
        if (IERC721(collection).ownerOf(tokenId) != msg.sender) revert NotSourceOwner();
    }

    function _requireERC721(address collection) private view {
        if (!ERC165Checker.supportsInterface(collection, type(IERC721).interfaceId)) {
            revert InvalidCollection(collection);
        }
    }
}
