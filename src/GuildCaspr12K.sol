// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IERC4906} from "./interfaces/IERC4906.sol";
import {IERC5192} from "./interfaces/IERC5192.sol";
import {IExternalBadgeAnchor} from "./interfaces/IExternalBadgeAnchor.sol";
import {IScoreboardHook} from "./interfaces/IScoreboardHook.sol";
import {CasprFaces} from "./lib/CasprFaces.sol";

/// @title GuildCaspr12K
/// @notice CASPr Guild Badges: 12,000 free-mint collectables in four cohorts of 3,000. A badge is
///         freely tradable until its holder opts in to a lock, which makes it a soulbound team badge
///         and gives it a share of its cohort's weight bucket.
/// @dev No owner, proxy, burn, payable function or ERC-20. `authority` can mint cohort 0 and nothing
///      else. The only external calls are view calls (STATICCALL) to the scoreboard hook and to a
///      holder's chosen anchor, and the receiver check of `safeTransferFrom`. Every rule is listed in
///      README.md and docs/SECURITY.md.
contract GuildCaspr12K is ERC721, IERC4906, IERC5192 {
    /// @notice The four cohorts, each capped at {COHORT_CAP}.
    enum Cohort {
        IMD_EXCLUSIVE,
        PROOF_HOUSE,
        GAME_LEADERS,
        ATPROTO_BRIDGE
    }

    /// @notice The lock states. Both locked states refuse transfers and carry weight.
    enum LockState {
        UNLOCKED,
        HOLDER_BADGE,
        EXTERNAL_LOCKED
    }

    struct Badge {
        Cohort cohort;
        LockState lockState;
        address externalAnchor;
    }

    struct Recovery {
        address newWallet;
        uint256 readyAt;
        uint256 maxTokenId;
    }

    struct GuardianApproval {
        address newWallet;
        uint64 approvedAt;
    }

    /// @notice Emitted once for every badge minted.
    event BadgeMinted(uint256 indexed tokenId, Cohort indexed cohort, uint8 face);
    /// @notice Emitted, with {Locked}, when a badge is locked to an external anchor.
    event ExternalAnchorSet(uint256 indexed tokenId, address indexed anchor);
    /// @notice Emitted when a cohort 3 badge is bound to a DID, at mint and on each move. An empty `did`
    ///         means a transfer has ended the binding.
    event AtDidBound(uint256 indexed tokenId, string did);
    /// @notice Emitted when a holder sets or clears a tile label.
    event TileLabelSet(uint256 indexed tokenId, bytes32 labelHash);
    /// @notice Emitted when a wallet names its guardians. `epoch` is the new epoch.
    event GuardiansSet(address indexed wallet, address[3] guardians, uint256 epoch);
    /// @notice Emitted on every guardian approval.
    event RecoveryApproved(address indexed wallet, address indexed newWallet, address indexed guardian, uint256 epoch);
    /// @notice Emitted when a quorum starts the timelock towards `newWallet`.
    event RecoveryScheduled(address indexed wallet, address indexed newWallet, uint256 epoch, uint256 readyAt);
    /// @notice Emitted when the wallet cancels. `epoch` is the new epoch.
    event RecoveryCancelled(address indexed wallet, uint256 epoch);
    /// @notice Emitted when badges are recovered and the recovery ends. `epoch` is the new epoch.
    event RecoveryExecuted(address indexed wallet, address indexed newWallet, uint256 epoch, uint256[] tokenIds);
    /// @notice Emitted when badges are recovered and the recovery stands. `epoch` is unchanged.
    event RecoveryBatchExecuted(address indexed wallet, address indexed newWallet, uint256 epoch, uint256[] tokenIds);

    /// @notice A constructor argument is the zero address.
    error ZeroAddress();
    /// @notice The caller is not the authority.
    error NotAuthority(address caller);
    /// @notice All 3,000 badges of the cohort are minted.
    error CohortSoldOut(Cohort cohort);
    /// @notice The scoreboard hook does not qualify the caller.
    error NotQualified(address caller);
    /// @notice The caller has already minted its one GAME_LEADERS badge.
    error AlreadyMintedGameLeader(address caller);
    /// @notice The text is not "did:plc:" followed by 24 characters of a-z2-7.
    error InvalidDid();
    /// @notice The DID is bound to a badge now.
    error DidInUse(uint256 boundTokenId);
    /// @notice Only ATPROTO_BRIDGE badges carry a DID.
    error NotAtprotoBadge(uint256 tokenId);
    /// @notice The caller does not own the badge. Approvals do not count.
    error NotBadgeOwner(uint256 tokenId, address caller);
    /// @notice The badge is locked: it can be neither transferred nor locked again.
    error BadgeLocked(uint256 tokenId);
    /// @notice The badge is not in the lock state this call unlocks.
    error WrongLockState(uint256 tokenId, LockState current);
    /// @notice The anchor has no code, so it could never permit an unlock.
    error InvalidAnchor(address anchor);
    /// @notice The anchor does not permit the unlock now.
    error AnchorRefusedUnlock(uint256 tokenId, address anchor);
    /// @notice A guardian is zero, repeated, or the wallet itself.
    error InvalidGuardian(address guardian);
    /// @notice The caller is not a guardian of the wallet.
    error NotGuardian(address wallet, address caller);
    /// @notice The new wallet is zero or the wallet being recovered.
    error InvalidNewWallet(address newWallet);
    /// @notice The guardian's counted approval is already for this new wallet.
    error AlreadyApproved(address guardian, address newWallet);
    /// @notice The wallet has nothing to cancel, or no quorum to execute.
    error NoRecovery(address wallet);
    /// @notice Only the approved new wallet may execute.
    error NotNewWallet(address caller, address newWallet);
    /// @notice The timelock runs until `readyAt`.
    error RecoveryNotReady(uint256 readyAt);
    /// @notice The seven-day execution window after the timelock has closed.
    error RecoveryExpired(uint256 expiresAt);
    /// @notice The token was minted after the quorum scheduled this recovery.
    error TokenAfterRecoverySnapshot(uint256 tokenId, uint256 maxTokenId);
    /// @notice The list of tokens is empty.
    error EmptyTokenList();

    /// @notice Maximum supply of each cohort.
    uint256 public constant COHORT_CAP = 3000;
    /// @notice Weight bucket shared by the locked badges of cohort 0, in basis points.
    uint256 public constant IMD_BUCKET_BPS = 200;
    /// @notice Weight bucket shared by the locked badges of cohorts 1 to 3, in basis points.
    uint256 public constant CORE_BUCKET_BPS = 9800;
    /// @notice Guardian approvals needed on one new wallet.
    uint256 public constant RECOVERY_QUORUM = 2;
    /// @notice Time between the quorum and the first moment a recovery can execute.
    uint256 public constant RECOVERY_DELAY = 2 days;
    /// @notice Executions are allowed through readyAt + RECOVERY_WINDOW, inclusive. A guardian approval
    ///         that has not reached a quorum counts through its own time + RECOVERY_WINDOW, inclusive.
    uint256 public constant RECOVERY_WINDOW = 7 days;

    /// @dev One basis point of a weight of 1e18.
    uint256 private constant WAD_PER_BPS = 1e14;

    /// @notice Scoreboard that gates GAME_LEADERS.
    IScoreboardHook public immutable scoreboardHook;
    /// @notice The one wallet that may mint IMD_EXCLUSIVE. It has no other power.
    address public immutable authority;

    /// @notice Badges minted. Token ids are 1 to totalSupply, in mint order.
    uint256 public totalSupply;
    /// @notice Badges minted in each cohort.
    mapping(Cohort cohort => uint256 count) public cohortMinted;
    /// @notice Badges of each cohort in either locked state.
    mapping(Cohort cohort => uint256 count) public cohortLockedCount;
    /// @notice Whether a wallet has minted its one GAME_LEADERS badge.
    mapping(address wallet => bool minted) public hasMintedGameLeader;
    /// @notice The badge a DID is bound to, or 0.
    mapping(string did => uint256 tokenId) public tokenIdOfDid;
    /// @notice Recovery epoch of a wallet. It only rises, and approvals of older epochs are void.
    mapping(address wallet => uint256 epoch) public epoch;

    mapping(uint256 tokenId => Badge badge) private _badges;
    mapping(uint256 tokenId => string did) private _atDids;
    mapping(uint256 tokenId => bytes32 labelHash) private _tileLabels;
    mapping(address wallet => address[3] guardians) private _guardians;
    mapping(address wallet => mapping(uint256 epoch => Recovery recovery)) private _recoveries;
    mapping(address wallet => mapping(uint256 epoch => mapping(address guardian => GuardianApproval approval))) private
        _approvals;

    /// @param scoreboardHook_ Scoreboard that gates GAME_LEADERS.
    /// @param authority_ The wallet that may mint IMD_EXCLUSIVE.
    constructor(address scoreboardHook_, address authority_) ERC721("CASPr Guild Badges", "CASPR") {
        if (scoreboardHook_ == address(0) || authority_ == address(0)) revert ZeroAddress();
        scoreboardHook = IScoreboardHook(scoreboardHook_);
        authority = authority_;
    }

    // ---------------------------------------------------------------------------------------------
    // Minting
    // ---------------------------------------------------------------------------------------------

    /// @notice Mint one IMD_EXCLUSIVE badge to `to`. Authority only.
    function mintImdExclusive(address to) external returns (uint256 tokenId) {
        if (msg.sender != authority) revert NotAuthority(msg.sender);
        return _mintBadge(to, Cohort.IMD_EXCLUSIVE);
    }

    /// @notice Mint one PROOF_HOUSE badge to the caller. Open to everyone.
    function mintProofHouse() external returns (uint256 tokenId) {
        return _mintBadge(msg.sender, Cohort.PROOF_HOUSE);
    }

    /// @notice Mint the caller's one GAME_LEADERS badge, if the scoreboard qualifies the caller now.
    function mintGameLeader() external returns (uint256 tokenId) {
        if (hasMintedGameLeader[msg.sender]) revert AlreadyMintedGameLeader(msg.sender);
        if (!scoreboardHook.isQualifiedTopScorer(msg.sender)) revert NotQualified(msg.sender);
        hasMintedGameLeader[msg.sender] = true;
        return _mintBadge(msg.sender, Cohort.GAME_LEADERS);
    }

    /// @notice Mint one ATPROTO_BRIDGE badge to the caller, bound to `did`.
    /// @dev The DID is the caller's claim: nothing on chain proves control of it.
    function mintAtprotoBridge(string calldata did) external returns (uint256 tokenId) {
        tokenId = _mintBadge(msg.sender, Cohort.ATPROTO_BRIDGE);
        _bindDid(tokenId, did);
    }

    // ---------------------------------------------------------------------------------------------
    // DIDs and tile labels
    // ---------------------------------------------------------------------------------------------

    /// @notice Bind your ATPROTO_BRIDGE badge to a DID no badge is bound to. Its old DID, if any, is freed.
    function bindAtDid(uint256 tokenId, string calldata did) external {
        _requireBadgeOwner(tokenId);
        if (_badges[tokenId].cohort != Cohort.ATPROTO_BRIDGE) revert NotAtprotoBadge(tokenId);
        // The new DID is checked while the old one is still taken, so rebinding to it reverts.
        string memory oldDid = _atDids[tokenId];
        _bindDid(tokenId, did);
        delete tokenIdOfDid[oldDid];
        emit MetadataUpdate(tokenId);
    }

    /// @notice Set the label hash of your badge, or clear it with zero.
    function setSwornTileLabel(uint256 tokenId, bytes32 labelHash) external {
        _requireBadgeOwner(tokenId);
        _tileLabels[tokenId] = labelHash;
        emit TileLabelSet(tokenId, labelHash);
        emit MetadataUpdate(tokenId);
    }

    // ---------------------------------------------------------------------------------------------
    // Locks
    // ---------------------------------------------------------------------------------------------

    /// @notice Soulbind your badge and activate its weight. {unlockFromBadge} undoes it at any time.
    function lockAsBadge(uint256 tokenId) external {
        _lock(tokenId, LockState.HOLDER_BADGE, address(0));
    }

    /// @notice Undo {lockAsBadge}: no fee, no delay, no condition.
    function unlockFromBadge(uint256 tokenId) external {
        _requireBadgeOwner(tokenId);
        _requireLockState(tokenId, LockState.HOLDER_BADGE);
        _unlock(tokenId);
    }

    /// @notice Lock your badge until `anchor` permits the unlock.
    /// @dev An anchor that never permits it, or stops working, locks the badge for good. Nobody can
    ///      override an anchor. Social recovery can still move the badge, locked, to a new wallet.
    function lockToExternalBadge(uint256 tokenId, address anchor) external {
        if (anchor.code.length == 0) revert InvalidAnchor(anchor);
        _lock(tokenId, LockState.EXTERNAL_LOCKED, anchor);
        emit ExternalAnchorSet(tokenId, anchor);
    }

    /// @notice Undo {lockToExternalBadge}, if the badge's anchor permits it.
    function unlockFromExternalBadge(uint256 tokenId) external {
        _requireBadgeOwner(tokenId);
        _requireLockState(tokenId, LockState.EXTERNAL_LOCKED);
        address anchor = _badges[tokenId].externalAnchor;
        if (!IExternalBadgeAnchor(anchor).canUnlock(address(this), tokenId, msg.sender)) {
            revert AnchorRefusedUnlock(tokenId, anchor);
        }
        _unlock(tokenId);
    }

    // ---------------------------------------------------------------------------------------------
    // Social recovery
    // ---------------------------------------------------------------------------------------------

    /// @notice Name the caller's three guardians. Voids every approval given so far.
    function setGuardians(address[3] calldata guardians) external {
        for (uint256 i; i < 3; ++i) {
            address guardian = guardians[i];
            if (guardian == address(0) || guardian == msg.sender || guardian == guardians[(i + 1) % 3]) {
                revert InvalidGuardian(guardian);
            }
        }
        _guardians[msg.sender] = guardians;
        emit GuardiansSet(msg.sender, guardians, ++epoch[msg.sender]);
    }

    /// @notice As a guardian of `wallet`, approve moving its badges to `newWallet`.
    /// @dev A guardian has one standing approval, and a later one replaces it. An approval counts for
    ///      {RECOVERY_WINDOW} from the moment it is given; after that the guardian may give it again.
    ///      The second counted approval on one new wallet starts the timelock and uses up every
    ///      approval given so far. A scheduled recovery stands until it expires, {executeBadgeRecovery}
    ///      ends it, the wallet voids it, or two fresh approvals on another wallet replace it. The first
    ///      approval after expiry starts a new epoch, so no stale vote can renew an expired recovery.
    function initiateOrApproveRecovery(address wallet, address newWallet) external {
        address[3] memory guardians = _guardians[wallet];
        if (msg.sender != guardians[0] && msg.sender != guardians[1] && msg.sender != guardians[2]) {
            revert NotGuardian(wallet, msg.sender);
        }
        if (newWallet == address(0) || newWallet == wallet) revert InvalidNewWallet(newWallet);

        uint256 current = epoch[wallet];
        if (_isExpired(_recoveries[wallet][current])) current = ++epoch[wallet];
        mapping(address guardian => GuardianApproval) storage approved = _approvals[wallet][current];
        if (_countedApproval(approved[msg.sender]) == newWallet) revert AlreadyApproved(msg.sender, newWallet);
        approved[msg.sender] = GuardianApproval({newWallet: newWallet, approvedAt: uint64(block.timestamp)});
        emit RecoveryApproved(wallet, newWallet, msg.sender, current);

        uint256 approvals;
        for (uint256 i; i < 3; ++i) {
            if (_countedApproval(approved[guardians[i]]) == newWallet) ++approvals;
        }
        Recovery storage recovery = _recoveries[wallet][current];
        if (approvals >= RECOVERY_QUORUM && recovery.newWallet != newWallet) {
            uint256 readyAt = block.timestamp + RECOVERY_DELAY;
            recovery.newWallet = newWallet;
            recovery.readyAt = readyAt;
            recovery.maxTokenId = totalSupply;
            // Used up, so that no leftover approval lets one guardian alone replace this recovery.
            for (uint256 i; i < 3; ++i) {
                delete approved[guardians[i]];
            }
            emit RecoveryScheduled(wallet, newWallet, current, readyAt);
        }
    }

    /// @notice Void every approval to recover the calling wallet, before or after the quorum.
    function cancelRecovery() external {
        address[3] memory guardians = _guardians[msg.sender];
        uint256 current = epoch[msg.sender];
        mapping(address guardian => GuardianApproval) storage approved = _approvals[msg.sender][current];
        if (
            _recoveries[msg.sender][current].newWallet == address(0) && approved[guardians[0]].newWallet == address(0)
                && approved[guardians[1]].newWallet == address(0) && approved[guardians[2]].newWallet == address(0)
        ) revert NoRecovery(msg.sender);
        emit RecoveryCancelled(msg.sender, ++epoch[msg.sender]);
    }

    /// @notice Take snapshot-eligible badges of `wallet` during the approved recovery window.
    /// @dev Lock states, anchors and counts stay as they are. One execution ends the recovery: badges
    ///      left out of the list need a new quorum and timelock. A wallet holding more badges than one
    ///      transaction can move is emptied with {executeBadgeRecoveryBatch} first.
    function executeBadgeRecovery(address wallet, uint256[] calldata tokenIds) external {
        Recovery memory recovery = _requireExecutableRecovery(wallet, tokenIds.length);
        uint256 newEpoch = ++epoch[wallet];
        _moveRecovered(wallet, recovery, tokenIds);
        emit RecoveryExecuted(wallet, recovery.newWallet, newEpoch, tokenIds);
    }

    /// @notice Take snapshot-eligible badges during the recovery window and leave the schedule
    ///         standing for the next list. Only the approved new wallet may execute.
    /// @dev The same quorum, timelock, caller and list rules as {executeBadgeRecovery}; only the epoch
    ///      is not raised. Every batch uses the original expiry and token-id snapshot; executing a
    ///      batch never extends either. The wallet may still cancel or replace its guardians.
    function executeBadgeRecoveryBatch(address wallet, uint256[] calldata tokenIds) external {
        Recovery memory recovery = _requireExecutableRecovery(wallet, tokenIds.length);
        _moveRecovered(wallet, recovery, tokenIds);
        emit RecoveryBatchExecuted(wallet, recovery.newWallet, epoch[wallet], tokenIds);
    }

    // ---------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------

    /// @notice Cohort of a badge.
    function cohortOf(uint256 tokenId) external view returns (Cohort) {
        _requireOwned(tokenId);
        return _badges[tokenId].cohort;
    }

    /// @notice CASPr face of a badge, 0..8: Gamma, Delta, Theta, Lambda, Xi, Pi, Sigma, Phi, Psi.
    function casprFaceOf(uint256 tokenId) external view returns (uint8) {
        _requireOwned(tokenId);
        return _faceOf(tokenId);
    }

    /// @notice Lock state of a badge.
    function lockStateOf(uint256 tokenId) external view returns (LockState) {
        _requireOwned(tokenId);
        return _badges[tokenId].lockState;
    }

    /// @inheritdoc IERC5192
    function locked(uint256 tokenId) external view returns (bool) {
        _requireOwned(tokenId);
        return _badges[tokenId].lockState != LockState.UNLOCKED;
    }

    /// @notice The anchor a badge is locked to, or zero unless it is EXTERNAL_LOCKED.
    function externalAnchorOf(uint256 tokenId) external view returns (address) {
        _requireOwned(tokenId);
        return _badges[tokenId].externalAnchor;
    }

    /// @notice Weight of a badge now, as a fraction of 1e18, rounded down. Zero while unlocked.
    function activeWeightWad(uint256 tokenId) external view returns (uint256) {
        _requireOwned(tokenId);
        Badge storage badge = _badges[tokenId];
        if (badge.lockState == LockState.UNLOCKED) return 0;
        if (badge.cohort == Cohort.IMD_EXCLUSIVE) {
            return IMD_BUCKET_BPS * WAD_PER_BPS / cohortLockedCount[Cohort.IMD_EXCLUSIVE];
        }
        return CORE_BUCKET_BPS * WAD_PER_BPS
            / (cohortLockedCount[Cohort.PROOF_HOUSE]
                + cohortLockedCount[Cohort.GAME_LEADERS]
                + cohortLockedCount[Cohort.ATPROTO_BRIDGE]);
    }

    /// @notice DID a badge is bound to, or the empty string outside ATPROTO_BRIDGE and after a transfer.
    function atDidOf(uint256 tokenId) external view returns (string memory) {
        _requireOwned(tokenId);
        return _atDids[tokenId];
    }

    /// @notice Label hash of a badge, or zero if none is set.
    function tileLabelOf(uint256 tokenId) external view returns (bytes32) {
        _requireOwned(tokenId);
        return _tileLabels[tokenId];
    }

    /// @notice Hash of a stack of badges in the given order:
    ///         keccak256(abi.encode(uint256[] tokenIds, uint8[] faces, bytes32[] labels)).
    function stackedAvatarHash(uint256[] calldata tokenIds) external view returns (bytes32) {
        uint256 length = tokenIds.length;
        if (length == 0) revert EmptyTokenList();
        uint8[] memory faces = new uint8[](length);
        bytes32[] memory labels = new bytes32[](length);
        for (uint256 i; i < length; ++i) {
            _requireOwned(tokenIds[i]);
            faces[i] = _faceOf(tokenIds[i]);
            labels[i] = _tileLabels[tokenIds[i]];
        }
        return keccak256(abi.encode(tokenIds, faces, labels));
    }

    /// @notice The three guardians of a wallet, all zero if it never named any.
    function guardiansOf(address wallet) external view returns (address[3] memory) {
        return _guardians[wallet];
    }

    /// @notice The new wallet a guardian's counted approval names for `wallet`, or zero. Scheduling a
    ///         recovery and a new epoch both clear it.
    /// @dev Zero as well once the approval is older than {RECOVERY_WINDOW}, and for every approval of
    ///      an epoch whose scheduled recovery has expired: the next vote will not count either.
    function recoveryApprovalOf(address wallet, address guardian) external view returns (address) {
        uint256 current = epoch[wallet];
        if (_isExpired(_recoveries[wallet][current])) return address(0);
        return _countedApproval(_approvals[wallet][current][guardian]);
    }

    /// @notice The scheduled recovery of `wallet`, both zero if there is none.
    function recoveryOf(address wallet) external view returns (address newWallet, uint256 readyAt) {
        Recovery storage recovery = _recoveries[wallet][epoch[wallet]];
        return (recovery.newWallet, recovery.readyAt);
    }

    /// @notice Expiry and scheduling-time highest token id; both zero if the epoch has no recovery.
    /// @dev Expired schedules remain visible until cancelled, executed or reset by a guardian vote.
    function recoveryBounds(address wallet) external view returns (uint256 expiresAt, uint256 maxTokenId) {
        Recovery storage recovery = _recoveries[wallet][epoch[wallet]];
        if (recovery.newWallet == address(0)) return (0, 0);
        return (uint256(recovery.readyAt) + RECOVERY_WINDOW, recovery.maxTokenId);
    }

    /// @notice Base64 JSON metadata with the badge's exact CASPr hexagon as a base64 SVG image.
    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        uint8 face = _faceOf(tokenId);
        string memory json = string.concat(
            '{"name":"CASPr Guild Badge #',
            Strings.toString(tokenId),
            '","description":"One of 12,000 CASPr Guild Badges: a single exact CASPr hexagon, ',
            'a collectable its holder can lock as a team badge.","image":"data:image/svg+xml;base64,',
            Base64.encode(bytes(CasprFaces.svg(face))),
            '","attributes":',
            _attributes(tokenId, face),
            "}"
        );
        return string.concat("data:application/json;base64,", Base64.encode(bytes(json)));
    }

    /// @notice ERC-165: ERC-721 and its metadata, ERC-4906 and ERC-5192.
    function supportsInterface(bytes4 interfaceId) public view override returns (bool) {
        // ERC-4906 fixes its identifier; type(IERC4906).interfaceId would be zero.
        return interfaceId == bytes4(0x49064906) || interfaceId == type(IERC5192).interfaceId
            || super.supportsInterface(interfaceId);
    }

    // ---------------------------------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------------------------------

    /// @dev Every ERC-721 transfer passes here, and a locked badge stops. Mints pass as unlocked. A DID is
    ///      its holder's claim, so it ends when the badge goes to someone else. Recovery skips this.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        if (_badges[tokenId].lockState != LockState.UNLOCKED) revert BadgeLocked(tokenId);
        from = super._update(to, tokenId, auth);
        if (from != to && bytes(_atDids[tokenId]).length != 0) {
            delete tokenIdOfDid[_atDids[tokenId]];
            delete _atDids[tokenId];
            emit AtDidBound(tokenId, "");
            emit MetadataUpdate(tokenId);
        }
    }

    /// @dev Uses _mint, not _safeMint: the receiver is never called.
    function _mintBadge(address to, Cohort cohort) private returns (uint256 tokenId) {
        if (cohortMinted[cohort] >= COHORT_CAP) revert CohortSoldOut(cohort);
        ++cohortMinted[cohort];
        tokenId = ++totalSupply;
        _badges[tokenId].cohort = cohort;
        _mint(to, tokenId);
        emit BadgeMinted(tokenId, cohort, _faceOf(tokenId));
        emit Unlocked(tokenId);
    }

    function _bindDid(uint256 tokenId, string calldata did) private {
        _requireValidDid(bytes(did));
        uint256 boundTokenId = tokenIdOfDid[did];
        if (boundTokenId != 0) revert DidInUse(boundTokenId);
        tokenIdOfDid[did] = tokenId;
        _atDids[tokenId] = did;
        emit AtDidBound(tokenId, did);
    }

    function _lock(uint256 tokenId, LockState newState, address anchor) private {
        _requireBadgeOwner(tokenId);
        Badge storage badge = _badges[tokenId];
        if (badge.lockState != LockState.UNLOCKED) revert BadgeLocked(tokenId);
        badge.lockState = newState;
        badge.externalAnchor = anchor;
        ++cohortLockedCount[badge.cohort];
        emit Locked(tokenId);
        emit MetadataUpdate(tokenId);
    }

    function _unlock(uint256 tokenId) private {
        Badge storage badge = _badges[tokenId];
        badge.lockState = LockState.UNLOCKED;
        badge.externalAnchor = address(0);
        --cohortLockedCount[badge.cohort];
        emit Unlocked(tokenId);
        emit MetadataUpdate(tokenId);
    }

    /// @dev Whether a recovery was scheduled and its execution window has closed.
    function _isExpired(Recovery storage recovery) private view returns (bool) {
        return recovery.newWallet != address(0) && block.timestamp > uint256(recovery.readyAt) + RECOVERY_WINDOW;
    }

    /// @dev The new wallet an approval names while it counts, or zero once it has lapsed.
    function _countedApproval(GuardianApproval storage approval) private view returns (address) {
        if (block.timestamp > uint256(approval.approvedAt) + RECOVERY_WINDOW) return address(0);
        return approval.newWallet;
    }

    /// @dev Snapshot the authorization before a final execution advances the epoch.
    function _requireExecutableRecovery(address wallet, uint256 listLength)
        private
        view
        returns (Recovery memory recovery)
    {
        recovery = _recoveries[wallet][epoch[wallet]];
        if (recovery.newWallet == address(0)) revert NoRecovery(wallet);
        if (msg.sender != recovery.newWallet) revert NotNewWallet(msg.sender, recovery.newWallet);
        if (block.timestamp < recovery.readyAt) revert RecoveryNotReady(recovery.readyAt);
        uint256 expiresAt = uint256(recovery.readyAt) + RECOVERY_WINDOW;
        if (block.timestamp > expiresAt) revert RecoveryExpired(expiresAt);
        if (listLength == 0) revert EmptyTokenList();
    }

    /// @dev Moves the wallet's listed badges as they are, or reverts if one is not the wallet's.
    function _moveRecovered(address wallet, Recovery memory recovery, uint256[] calldata tokenIds) private {
        for (uint256 i; i < tokenIds.length; ++i) {
            if (tokenIds[i] > recovery.maxTokenId) {
                revert TokenAfterRecoverySnapshot(tokenIds[i], recovery.maxTokenId);
            }
            address owner = _requireOwned(tokenIds[i]);
            if (owner != wallet) revert ERC721IncorrectOwner(wallet, tokenIds[i], owner);
            // Past the lock check of this contract's own _update, the only place that skips it.
            super._update(recovery.newWallet, tokenIds[i], address(0));
        }
    }

    function _requireBadgeOwner(uint256 tokenId) private view {
        if (_requireOwned(tokenId) != msg.sender) revert NotBadgeOwner(tokenId, msg.sender);
    }

    function _requireLockState(uint256 tokenId, LockState expected) private view {
        LockState current = _badges[tokenId].lockState;
        if (current != expected) revert WrongLockState(tokenId, current);
    }

    function _requireValidDid(bytes calldata did) private pure {
        if (did.length != 32 || bytes8(did[:8]) != "did:plc:") revert InvalidDid();
        for (uint256 i = 8; i < 32; ++i) {
            bytes1 char = did[i];
            if (!((char >= "a" && char <= "z") || (char >= "2" && char <= "7"))) revert InvalidDid();
        }
    }

    /// @dev Ids are given in mint order, so the nine faces come in turn across the collection.
    function _faceOf(uint256 tokenId) private pure returns (uint8) {
        return uint8((tokenId - 1) % CasprFaces.FACE_COUNT);
    }

    /// @dev Every value is ASCII from a fixed set or a validated DID, so none needs JSON escaping.
    function _attributes(uint256 tokenId, uint8 face) private view returns (string memory) {
        Badge storage badge = _badges[tokenId];
        string memory did = _atDids[tokenId];
        bytes32 label = _tileLabels[tokenId];
        return string.concat(
            "[",
            _attribute("Cohort", _cohortName(badge.cohort)),
            ",",
            _attribute("Face", CasprFaces.faceName(face)),
            ",",
            _attribute("Lock State", _lockStateName(badge.lockState)),
            bytes(did).length == 0 ? "" : string.concat(",", _attribute("AT DID", did)),
            label == 0 ? "" : string.concat(",", _attribute("Tile Label", Strings.toHexString(uint256(label), 32))),
            "]"
        );
    }

    function _attribute(string memory trait, string memory value) private pure returns (string memory) {
        return string.concat('{"trait_type":"', trait, '","value":"', value, '"}');
    }

    function _cohortName(Cohort cohort) private pure returns (string memory) {
        if (cohort == Cohort.IMD_EXCLUSIVE) return "IMD_EXCLUSIVE";
        if (cohort == Cohort.PROOF_HOUSE) return "PROOF_HOUSE";
        if (cohort == Cohort.GAME_LEADERS) return "GAME_LEADERS";
        return "ATPROTO_BRIDGE";
    }

    function _lockStateName(LockState state) private pure returns (string memory) {
        if (state == LockState.UNLOCKED) return "UNLOCKED";
        if (state == LockState.HOLDER_BADGE) return "HOLDER_BADGE";
        return "EXTERNAL_LOCKED";
    }
}
