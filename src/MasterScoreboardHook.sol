// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {HouseCollections} from "./HouseCollections.sol";
import {IMasterCounter, MasterCountNFT, RECEIPT_LIMIT} from "./MasterCountNFT.sol";
import {TopScorers} from "./TopScorers.sol";

/// @notice Free ERC-721 scoreboard receipts and live top-3,000 qualification.
/// @dev Abstract only to let tests use a local signing key. The launched subclass fixes the authority.
abstract contract ScoreboardHook is ERC721, ReentrancyGuard, HouseCollections, TopScorers {
    uint256 public constant MAX_SUPPLY = RECEIPT_LIMIT;
    uint256 public constant MAX_POINTER_BYTES = 256;
    IMasterCounter public immutable masterNFT;

    struct Receipt {
        address player;
        uint8 level;
        uint256 score;
        bytes32 replayHash;
        string pointer;
        address sourceCollection;
        uint256 sourceTokenId;
        uint8 modeId;
        uint8 setId;
    }

    mapping(uint256 id => Receipt) private _receipts;
    mapping(bytes32 replayHash => uint256 receiptId) public replayReceipt;
    mapping(address collection => mapping(uint256 sourceId => uint256 receiptId)) public sourceReceipt;

    error NotPlayer();
    error InvalidPointerLength();
    error PointerHashMismatch();
    error ReplayAlreadyUsed();
    error SourceAlreadyRedeemed();

    event ScoreboardMinted(
        uint256 indexed receiptId,
        address indexed player,
        bytes32 indexed replayHash,
        uint8 level,
        uint256 score,
        string pointer,
        address sourceCollection,
        uint256 sourceTokenId,
        uint8 modeId,
        uint8 setId
    );

    constructor(address directKey, address firstCollection, address secondCollection)
        ERC721("Master Scoreboard Counter", "MCOUNT")
        HouseCollections(directKey, firstCollection, secondCollection)
    {
        masterNFT = new MasterCountNFT(address(this));
    }

    /// @notice Second transaction after attestScore: redeem the exact signed run and owned source.
    function scoreboardMint(ScoreAuthorization calldata authorization, string calldata pointer)
        external
        nonReentrant
        returns (uint256 receiptId)
    {
        _validateMint(authorization, pointer);
        _requireAttested(authorization);
        return _mintScore(authorization, pointer);
    }

    /// @notice Verify the direct key's certificate and mint in one transaction from the player.
    function scoreboardMintWithSig(
        ScoreAuthorization calldata authorization,
        string calldata pointer,
        bytes calldata certificate
    ) external nonReentrant returns (uint256 receiptId) {
        _validateMint(authorization, pointer);
        _attestScore(authorization, certificate);
        return _mintScore(authorization, pointer);
    }

    function totalSupply() public view returns (uint256) {
        return masterNFT.masterCount();
    }

    function receiptOf(uint256 receiptId) external view returns (Receipt memory) {
        _requireOwned(receiptId);
        return _receipts[receiptId];
    }

    function tokenURI(uint256 receiptId) public view override returns (string memory) {
        _requireOwned(receiptId);
        return _receipts[receiptId].pointer;
    }

    function _validateMint(ScoreAuthorization calldata authorization, string calldata pointer) private view {
        if (msg.sender != authorization.player) revert NotPlayer();
        _validateAuthorization(authorization);
        if (bytes(pointer).length == 0 || bytes(pointer).length > MAX_POINTER_BYTES) revert InvalidPointerLength();
        if (keccak256(bytes(pointer)) != authorization.pointerHash) revert PointerHashMismatch();
        if (replayReceipt[authorization.replayHash] != 0) revert ReplayAlreadyUsed();
        if (sourceReceipt[authorization.sourceCollection][authorization.sourceTokenId] != 0) {
            revert SourceAlreadyRedeemed();
        }
    }

    function _mintScore(ScoreAuthorization calldata authorization, string calldata pointer)
        private
        returns (uint256 receiptId)
    {
        _verifySource(authorization.sourceCollection, authorization.sourceTokenId);
        receiptId = masterNFT.masterCount() + 1;
        if (receiptId > MAX_SUPPLY) revert MasterCountNFT.SupplyExhausted();

        nonceUsed[msg.sender][authorization.nonce] = true;
        replayReceipt[authorization.replayHash] = receiptId;
        sourceReceipt[authorization.sourceCollection][authorization.sourceTokenId] = receiptId;
        _receipts[receiptId] = Receipt({
            player: msg.sender,
            level: authorization.level,
            score: authorization.score,
            replayHash: authorization.replayHash,
            pointer: pointer,
            sourceCollection: authorization.sourceCollection,
            sourceTokenId: authorization.sourceTokenId,
            modeId: authorization.modeId,
            setId: authorization.setId
        });
        _recordScore(msg.sender, authorization.score, receiptId);
        emit ScoreboardMinted(
            receiptId,
            msg.sender,
            authorization.replayHash,
            authorization.level,
            authorization.score,
            pointer,
            authorization.sourceCollection,
            authorization.sourceTokenId,
            authorization.modeId,
            authorization.setId
        );
        // Settle every ledger and the immutable counter before the ERC-721 receiver callback.
        uint256 assignedId = masterNFT.incrementCount();
        assert(assignedId == receiptId);
        _safeMint(msg.sender, receiptId);
    }
}

/// @notice Immutable launch contract. No owner, proxy, fee, signer rotation or administrative mint.
contract MasterScoreboardHook is ScoreboardHook {
    constructor(address firstCollection, address secondCollection)
        ScoreboardHook(0x293a101C65A367263141E0F354f1c6fCD190CEf3, firstCollection, secondCollection)
    {}
}
