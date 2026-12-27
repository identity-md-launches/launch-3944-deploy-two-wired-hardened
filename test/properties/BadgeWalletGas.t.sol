// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GuildCaspr12K as Guild} from "src/GuildCaspr12K.sol";
import {QualificationStub} from "test/helpers/QualificationStub.sol";
import {IExternalBadgeAnchor} from "src/interfaces/IExternalBadgeAnchor.sol";
import {IScoreboardHook} from "src/interfaces/IScoreboardHook.sol";
import {WalletGas} from "./WalletGas.sol";

/// @dev Both safeTransferFrom overloads reach the try/catch in ERC721Utils. Use a
/// contract recipient that exercises its new ownership inside the callback.
contract BadgeWalletGasTest is WalletGas, IERC721Receiver, IExternalBadgeAnchor {
    enum Reply {
        Accept,
        WrongSelector,
        Decline
    }

    error Declined(uint256 id);
    event Received(address operator, address from, uint256 id, bytes data);

    string private constant OLD_DID = "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa";
    string private constant NEW_DID = "did:plc:zzzzzzzzzzzzzzzzzzzzzzzz";
    address private holder = makeAddr("holder");
    address private operator = makeAddr("operator");
    QualificationStub private hook;
    Guild private guild;
    uint256 private badge;
    Reply private reply;

    function setUp() public {
        vm.chainId(11_155_111);
        hook = new QualificationStub();
        guild = new Guild(address(hook), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        vm.startPrank(holder);
        badge = guild.mintAtprotoBridge(OLD_DID);
        guild.approve(operator, badge);
        vm.stopPrank();
    }

    function onERC721Received(address sender, address from, uint256 id, bytes calldata data) external returns (bytes4) {
        require(msg.sender == address(guild) && id == badge, "unexpected badge");
        require(guild.ownerOf(id) == address(this) && guild.getApproved(id) == address(0), "stale ERC721 state");
        require(bytes(guild.atDidOf(id)).length == 0 && guild.tokenIdOfDid(OLD_DID) == 0, "stale DID");
        emit Received(sender, from, id, data);
        if (data.length != 0) guild.bindAtDid(id, string(data));
        guild.lockAsBadge(id);
        // Even a rejection after nested state changes must roll back the entire transfer.
        if (reply == Reply.Decline) revert Declined(id);
        if (reply == Reply.WrongSelector) return bytes4(0);
        return IERC721Receiver.onERC721Received.selector;
    }

    function test_walletGas_safeTransferFrom() public {
        bytes memory data =
            abi.encodeWithSignature("safeTransferFrom(address,address,uint256)", holder, address(this), badge);
        assertSameAtWalletGas(holder, address(guild), data);

        vm.expectEmit(address(this));
        emit Received(holder, holder, badge, "");
        vm.prank(holder);
        guild.safeTransferFrom(holder, address(this), badge);
        _checkAccepted("");
    }

    function test_walletGas_safeTransferFromWithDataByApprovedOperator() public {
        bytes memory data = abi.encodeWithSignature(
            "safeTransferFrom(address,address,uint256,bytes)", holder, address(this), badge, bytes(NEW_DID)
        );
        assertSameAtWalletGas(operator, address(guild), data);

        vm.expectEmit(address(this));
        emit Received(operator, holder, badge, bytes(NEW_DID));
        _sendByOperator();
        _checkAccepted(NEW_DID);
    }

    function _sendByOperator() private {
        vm.prank(operator);
        guild.safeTransferFrom(holder, address(this), badge, bytes(NEW_DID));
    }

    function _checkAccepted(string memory expectedDid) private view {
        assertEq(guild.ownerOf(badge), address(this));
        assertEq(guild.balanceOf(holder), 0);
        assertEq(guild.balanceOf(address(this)), 1);
        assertEq(guild.getApproved(badge), address(0));
        assertEq(guild.tokenIdOfDid(OLD_DID), 0);
        assertEq(guild.atDidOf(badge), expectedDid);
        assertEq(guild.tokenIdOfDid(NEW_DID), bytes(expectedDid).length == 0 ? 0 : badge);
        assertTrue(guild.locked(badge));
        assertEq(guild.cohortLockedCount(Guild.Cohort.ATPROTO_BRIDGE), 1);
        assertEq(guild.activeWeightWad(badge), 98e16);
    }

    function test_receiverRevertBubblesAndRestoresApprovalAndDid() public {
        reply = Reply.Decline;
        vm.expectRevert(abi.encodeWithSelector(Declined.selector, badge));
        _sendByOperator();
        _checkRollbackAndRetry();
    }

    function test_wrongReceiverSelectorRollsBackNestedLockAndRebind() public {
        reply = Reply.WrongSelector;
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidReceiver.selector, address(this)));
        _sendByOperator();
        _checkRollbackAndRetry();
    }

    function _checkRollbackAndRetry() private {
        assertEq(guild.ownerOf(badge), holder);
        assertEq(guild.balanceOf(holder), 1);
        assertEq(guild.balanceOf(address(this)), 0);
        assertEq(guild.getApproved(badge), operator);
        assertEq(guild.atDidOf(badge), OLD_DID);
        assertEq(guild.tokenIdOfDid(OLD_DID), badge);
        assertEq(guild.tokenIdOfDid(NEW_DID), 0);
        assertFalse(guild.locked(badge));
        assertEq(guild.cohortLockedCount(Guild.Cohort.ATPROTO_BRIDGE), 0);
        assertEq(guild.activeWeightWad(badge), 0);

        reply = Reply.Accept;
        _sendByOperator();
        _checkAccepted(NEW_DID);
    }

    function test_walletGas_qualifiedMintReadsDeployedHook() public {
        vm.prank(holder);
        hook.postMockScore(0);
        assertSameAtWalletGas(holder, address(guild), abi.encodeCall(guild.mintGameLeader, ()));
        vm.expectCall(address(hook), abi.encodeCall(IScoreboardHook.isQualifiedTopScorer, (holder)), 1);
        vm.prank(holder);
        assertEq(guild.mintGameLeader(), badge + 1);
        assertTrue(guild.hasMintedGameLeader(holder));
    }

    function canUnlock(address collection, uint256 id, address caller) external view returns (bool) {
        return collection == address(guild) && id == badge && caller == holder && guild.locked(id);
    }

    function test_walletGas_externalUnlockConsultsAnchor() public {
        vm.prank(holder);
        guild.lockToExternalBadge(badge, address(this));
        assertSameAtWalletGas(holder, address(guild), abi.encodeCall(guild.unlockFromExternalBadge, (badge)));
        vm.expectCall(address(this), abi.encodeCall(IExternalBadgeAnchor.canUnlock, (address(guild), badge, holder)), 1);
        vm.prank(holder);
        guild.unlockFromExternalBadge(badge);
        assertFalse(guild.locked(badge));
        assertEq(guild.externalAnchorOf(badge), address(0));
        assertEq(guild.activeWeightWad(badge), 0);
    }
}
