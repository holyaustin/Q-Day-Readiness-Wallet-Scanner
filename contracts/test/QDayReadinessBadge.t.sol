// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {QDayReadinessBadge} from "../src/QDayReadinessBadge.sol";
import {PqcKeyStatusStandIn, PqcVerifyStandIn} from "./utils/PqcStandIns.sol";

/// @dev Local unit tests. Only the two precompiles are stand-ins (see utils/PqcStandIns.sol);
///      everything else is the real contract running in the real EVM.
contract QDayReadinessBadgeTest is Test {
    address constant KEY_STATUS = address(uint160(0xa02));
    address constant VERIFY = address(uint160(0xa01));

    QDayReadinessBadge badge;
    address alice;
    address bob;
    bytes alicePub;
    bytes bobPub;

    event BadgeMinted(address indexed owner, uint256 indexed tokenId, uint8 score, bytes32 auditHash, bytes32 pubkeyHash);
    event Locked(uint256 tokenId);

    function setUp() public {
        vm.warp(1_700_000_000);
        vm.etch(KEY_STATUS, address(new PqcKeyStatusStandIn()).code);
        vm.etch(VERIFY, address(new PqcVerifyStandIn()).code);

        badge = new QDayReadinessBadge();
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        alicePub = _pubkey(1);
        bobPub = _pubkey(2);
        _register(alice, alicePub, 1, true);
        _register(bob, bobPub, 1, true);
    }

    // ------------------------------------------------------------ helpers
    function _pubkey(uint8 seed) internal pure returns (bytes memory k) {
        k = new bytes(2592);
        for (uint256 i = 0; i < 2592; ++i) {
            k[i] = bytes1(uint8((i + seed) % 256));
        }
    }

    function _register(address who, bytes memory pub, uint8 algo, bool proven) internal {
        PqcKeyStatusStandIn(KEY_STATUS).setKey(who, true, algo, pub, proven);
    }

    function _audit(uint8 h, uint8 k, uint8 y) internal view returns (QDayReadinessBadge.Audit memory) {
        return QDayReadinessBadge.Audit({
            hybridHistory: h,
            kemStatus: k,
            hygiene: y,
            auditHash: keccak256("audit-report"),
            deadline: uint64(block.timestamp + 1 hours)
        });
    }

    /// @dev the stand-in verifier accepts keccak256(pubkey || message) as "signature"
    function _sign(bytes memory pub, bytes memory message) internal pure returns (bytes memory) {
        return abi.encodePacked(keccak256(abi.encodePacked(pub, message)));
    }

    function _signFor(address who, bytes memory pub, QDayReadinessBadge.Audit memory a)
        internal
        view
        returns (bytes memory)
    {
        return _sign(pub, badge.mintMessage(who, a));
    }

    function _mintAlice(uint8 h, uint8 k, uint8 y) internal returns (uint256 id) {
        QDayReadinessBadge.Audit memory a = _audit(h, k, y);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.prank(alice);
        id = badge.mint(a, sig);
    }

    // --------------------------------------------------------- happy path
    function test_mint_recordsScoreAndBindsKey() public {
        QDayReadinessBadge.Audit memory a = _audit(24, 20, 12);
        bytes memory sig = _signFor(alice, alicePub, a);

        vm.expectEmit(true, true, false, true);
        emit BadgeMinted(alice, 1, 35 + 24 + 20 + 12, a.auditHash, keccak256(alicePub));
        vm.prank(alice);
        uint256 id = badge.mint(a, sig);

        assertEq(id, 1);
        assertEq(badge.ownerOf(1), alice);
        assertEq(badge.badgeOf(alice), 1);
        assertEq(badge.nonces(alice), 1);

        QDayReadinessBadge.Readiness memory r = badge.readinessOf(alice);
        assertEq(r.score, 91);
        assertEq(r.keyBinding, 35);
        assertEq(r.hybridHistory, 24);
        assertEq(r.kemStatus, 20);
        assertEq(r.hygiene, 12);
        assertEq(r.algorithmId, 1);
        assertEq(r.auditHash, a.auditHash);
        assertEq(r.pubkeyHash, keccak256(alicePub));
        assertEq(r.auditedAt, uint64(block.timestamp));
    }

    function test_mintMessage_hasDocumentedLength() public view {
        QDayReadinessBadge.Audit memory a = _audit(1, 2, 3);
        bytes memory m = badge.mintMessage(alice, a);
        // tag(23) + chainid(32) + contract(20) + minter(20) + nonce(32) + 3 + pubkeyHash(32) + auditHash(32) + deadline(8)
        assertEq(m.length, bytes(badge.MESSAGE_TAG()).length + 179);
        assertEq(m.length, 202);
    }

    function test_minimumScoreIs35() public {
        _mintAlice(0, 0, 0);
        assertEq(badge.readinessOf(alice).score, 35);
    }

    function test_maximumScoreIs100() public {
        _mintAlice(30, 20, 15);
        assertEq(badge.readinessOf(alice).score, 100);
    }

    // ------------------------------------------------- key-registry gating
    function test_mint_revertsWhenKeyNotRegistered() public {
        address carol = makeAddr("carol");
        QDayReadinessBadge.Audit memory a = _audit(1, 1, 1);
        vm.prank(carol);
        vm.expectRevert(QDayReadinessBadge.KeyNotRegistered.selector);
        badge.mint(a, hex"00");
    }

    function test_mint_revertsWhenKeyIsNotMlDsa87() public {
        _register(alice, alicePub, 2, true);
        QDayReadinessBadge.Audit memory a = _audit(1, 1, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.KeyNotMlDsa87.selector, uint8(2)));
        badge.mint(a, hex"00");
    }

    function test_mint_revertsWhenPossessionNotProven() public {
        _register(alice, alicePub, 1, false);
        QDayReadinessBadge.Audit memory a = _audit(1, 1, 1);
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.KeyPossessionNotProven.selector);
        badge.mint(a, hex"00");
    }

    function test_mintMessage_revertsForUnregisteredAccount() public {
        vm.expectRevert(QDayReadinessBadge.KeyNotRegistered.selector);
        badge.mintMessage(makeAddr("nobody"), _audit(1, 1, 1));
    }

    // --------------------------------------------------- signature checks
    function test_mint_revertsOnSignatureForDifferentScores() public {
        QDayReadinessBadge.Audit memory signed_ = _audit(10, 10, 10);
        bytes memory sig = _signFor(alice, alicePub, signed_);
        QDayReadinessBadge.Audit memory submitted = _audit(30, 20, 15); // inflated after signing
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.BadPqcSignature.selector);
        badge.mint(submitted, sig);
    }

    function test_mint_revertsWhenSignedByWrongKey() public {
        QDayReadinessBadge.Audit memory a = _audit(5, 5, 5);
        bytes memory sigFromBobsKey = _sign(bobPub, badge.mintMessage(alice, a));
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.BadPqcSignature.selector);
        badge.mint(a, sigFromBobsKey);
    }

    function test_mint_signatureIsBoundToMinter() public {
        QDayReadinessBadge.Audit memory a = _audit(5, 5, 5);
        bytes memory aliceSig = _signFor(alice, alicePub, a);
        vm.prank(bob); // bob replays alice's signature
        vm.expectRevert(QDayReadinessBadge.BadPqcSignature.selector);
        badge.mint(a, aliceSig);
    }

    function test_mint_signatureIsBoundToContractInstance() public {
        QDayReadinessBadge.Audit memory a = _audit(5, 5, 5);
        bytes memory sig = _signFor(alice, alicePub, a);
        QDayReadinessBadge other = new QDayReadinessBadge();
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.BadPqcSignature.selector);
        other.mint(a, sig);
    }

    function test_mint_signatureIsBoundToChainId() public {
        QDayReadinessBadge.Audit memory a = _audit(5, 5, 5);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.chainId(12345);
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.BadPqcSignature.selector);
        badge.mint(a, sig);
    }

    function test_mint_revertsWhenExpired() public {
        QDayReadinessBadge.Audit memory a = _audit(5, 5, 5);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.warp(uint256(a.deadline) + 1);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(QDayReadinessBadge.SignatureExpired.selector, a.deadline, block.timestamp)
        );
        badge.mint(a, sig);
    }

    function test_mint_acceptsSignatureExactlyAtDeadline() public {
        QDayReadinessBadge.Audit memory a = _audit(5, 5, 5);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.warp(a.deadline);
        vm.prank(alice);
        badge.mint(a, sig);
        assertEq(badge.badgeOf(alice), 1);
    }

    // ------------------------------------------------------ range checks
    function test_mint_revertsWhenHybridHistoryAboveMax() public {
        QDayReadinessBadge.Audit memory a = _audit(31, 0, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.ComponentOutOfRange.selector, uint8(1), uint8(31), uint8(30)));
        badge.mint(a, hex"00");
    }

    function test_mint_revertsWhenKemAboveMax() public {
        QDayReadinessBadge.Audit memory a = _audit(0, 21, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.ComponentOutOfRange.selector, uint8(2), uint8(21), uint8(20)));
        badge.mint(a, hex"00");
    }

    function test_mint_revertsWhenHygieneAboveMax() public {
        QDayReadinessBadge.Audit memory a = _audit(0, 0, 16);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.ComponentOutOfRange.selector, uint8(3), uint8(16), uint8(15)));
        badge.mint(a, hex"00");
    }

    function testFuzz_scoreIsAlwaysSumOfComponents(uint8 h, uint8 k, uint8 y) public {
        h = uint8(bound(h, 0, 30));
        k = uint8(bound(k, 0, 20));
        y = uint8(bound(y, 0, 15));
        _mintAlice(h, k, y);
        QDayReadinessBadge.Readiness memory r = badge.readinessOf(alice);
        assertEq(r.score, 35 + h + k + y);
        assertLe(r.score, 100);
    }

    function testFuzz_rejectsAnyHybridHistoryAboveMax(uint8 h) public {
        vm.assume(h > 30);
        QDayReadinessBadge.Audit memory a = _audit(h, 0, 0);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.ComponentOutOfRange.selector, uint8(1), h, uint8(30)));
        badge.mint(a, hex"00");
    }

    // ------------------------------------------------- one badge / refresh
    function test_mint_revertsWhenAlreadyHasBadge() public {
        _mintAlice(1, 1, 1);
        QDayReadinessBadge.Audit memory a = _audit(2, 2, 2);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.AlreadyHasBadge.selector, uint256(1)));
        badge.mint(a, sig);
    }

    function test_refresh_updatesSameTokenAndBumpsNonce() public {
        _mintAlice(1, 1, 1);
        QDayReadinessBadge.Audit memory a = _audit(30, 20, 15);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.prank(alice);
        badge.refresh(a, sig);

        assertEq(badge.badgeOf(alice), 1);
        assertEq(badge.nonces(alice), 2);
        assertEq(badge.readinessOf(alice).score, 100);
    }

    function test_refresh_rejectsReplayOfPreviousSignature() public {
        QDayReadinessBadge.Audit memory a = _audit(7, 7, 7);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.prank(alice);
        badge.mint(a, sig);

        vm.prank(alice); // same signature, nonce has moved on
        vm.expectRevert(QDayReadinessBadge.BadPqcSignature.selector);
        badge.refresh(a, sig);
    }

    function test_refresh_revertsWithoutBadge() public {
        QDayReadinessBadge.Audit memory a = _audit(1, 1, 1);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.NoBadge.selector);
        badge.refresh(a, sig);
    }

    function test_burn_thenMintAgainGetsNewTokenId() public {
        _mintAlice(1, 1, 1);
        vm.prank(alice);
        badge.burn();

        assertEq(badge.badgeOf(alice), 0);
        vm.expectRevert(); // ERC721NonexistentToken
        badge.ownerOf(1);

        uint256 id2 = _mintAlice(2, 2, 2); // nonce persisted across burn
        assertEq(id2, 2);
        assertEq(badge.nonces(alice), 2);
    }

    function test_burn_revertsWithoutBadge() public {
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.NoBadge.selector);
        badge.burn();
    }

    function test_burn_cannotBeCalledForSomeoneElse() public {
        _mintAlice(1, 1, 1);
        vm.prank(bob); // bob has no badge; burn() only ever acts on msg.sender
        vm.expectRevert(QDayReadinessBadge.NoBadge.selector);
        badge.burn();
        assertEq(badge.ownerOf(1), alice);
    }

    // ------------------------------------------------------- soulbound
    function test_soulbound_transferFromReverts() public {
        uint256 id = _mintAlice(1, 1, 1);
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.Soulbound.selector);
        badge.transferFrom(alice, bob, id);
    }

    function test_soulbound_safeTransferFromReverts() public {
        uint256 id = _mintAlice(1, 1, 1);
        vm.prank(alice);
        vm.expectRevert(QDayReadinessBadge.Soulbound.selector);
        badge.safeTransferFrom(alice, bob, id);
    }

    function test_soulbound_approvalsRevert() public {
        uint256 id = _mintAlice(1, 1, 1);
        vm.startPrank(alice);
        vm.expectRevert(QDayReadinessBadge.Soulbound.selector);
        badge.approve(bob, id);
        vm.expectRevert(QDayReadinessBadge.Soulbound.selector);
        badge.setApprovalForAll(bob, true);
        vm.stopPrank();
    }

    function test_erc5192_lockedAndInterfaceId() public {
        uint256 id = _mintAlice(1, 1, 1);
        assertTrue(badge.locked(id));
        assertTrue(badge.supportsInterface(0xb45a3c0e)); // ERC-5192
        assertTrue(badge.supportsInterface(0x80ac58cd)); // ERC-721
        assertTrue(badge.supportsInterface(0x5b5e139f)); // ERC-721 Metadata
    }

    function test_erc5192_emitsLockedOnMint() public {
        QDayReadinessBadge.Audit memory a = _audit(1, 1, 1);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.expectEmit(false, false, false, true);
        emit Locked(1);
        vm.prank(alice);
        badge.mint(a, sig);
    }

    // ------------------------------------------------------- tokenURI
    function test_tokenURI_isOnChainBase64Json() public {
        uint256 id = _mintAlice(24, 20, 12);
        string memory uri = badge.tokenURI(id);
        assertTrue(_startsWith(uri, "data:application/json;base64,"));
        assertGt(bytes(uri).length, 200);
    }

    function test_tokenURI_revertsForUnknownToken() public {
        vm.expectRevert();
        badge.tokenURI(99);
    }

    // -------------------------------------------- fail-closed precompiles
    function test_mint_failsClosedWhenKeyStatusPrecompileInactive() public {
        vm.etch(KEY_STATUS, ""); // an inactive precompile "succeeds" with empty data on QoreChain
        QDayReadinessBadge.Audit memory a = _audit(1, 1, 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.PrecompileInactive.selector, KEY_STATUS));
        badge.mint(a, hex"00");
    }

    function test_mint_failsClosedWhenVerifyPrecompileInactive() public {
        QDayReadinessBadge.Audit memory a = _audit(1, 1, 1);
        bytes memory sig = _signFor(alice, alicePub, a);
        vm.etch(VERIFY, "");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(QDayReadinessBadge.PrecompileInactive.selector, VERIFY));
        badge.mint(a, sig);
    }

    // ---------------------------------------------------------- utils
    function _startsWith(string memory s, string memory prefix) internal pure returns (bool) {
        bytes memory a = bytes(s);
        bytes memory p = bytes(prefix);
        if (a.length < p.length) return false;
        for (uint256 i = 0; i < p.length; ++i) {
            if (a[i] != p[i]) return false;
        }
        return true;
    }
}
