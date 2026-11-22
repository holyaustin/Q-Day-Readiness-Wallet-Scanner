// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {QDayReadinessBadge} from "../../src/QDayReadinessBadge.sol";

/// @notice Tests against the REAL QoreChain testnet precompiles (no stand-ins, no vm.etch, no vm.mockCall).
///
///   forge test --match-path "test/fork/*" --fork-url https://evm-testnet.qore.host -vv
///
/// Without --fork-url the chain id is not 9800 and every test here is skipped, so a plain `forge test` stays
/// offline. Optionally set QDAY_REGISTERED_ACCOUNT=<0x address with a registered, proven ML-DSA-87 key> to also
/// exercise the real key registry (pubkey read) + real ML-DSA-87 verifier end to end.
contract QDayReadinessBadgeForkTest is Test {
    address constant KEY_STATUS = address(uint160(0xa02));
    address constant VERIFY = address(uint160(0xa01));

    QDayReadinessBadge badge;

    modifier onlyOnTestnetFork() {
        if (block.chainid != 9800) {
            vm.skip(true);
        }
        _;
    }

    function setUp() public {
        if (block.chainid == 9800) {
            badge = new QDayReadinessBadge();
        }
    }

    function _audit() internal view returns (QDayReadinessBadge.Audit memory) {
        return QDayReadinessBadge.Audit({
            hybridHistory: 10,
            kemStatus: 10,
            hygiene: 10,
            auditHash: keccak256("fork-test"),
            deadline: uint64(block.timestamp + 1 hours)
        });
    }

    /// @dev docs: "a call for an account without a key returns false, 0, 0x, false"
    function test_fork_keyStatusPrecompileIsActiveAndAnswersForUnregisteredAccount() public onlyOnTestnetFork {
        (bool ok, bytes memory ret) = KEY_STATUS.staticcall(abi.encodeWithSignature("pqcKeyStatus(address)", address(1)));
        assertTrue(ok, "staticcall failed");
        assertGe(ret.length, 160, "precompile inactive: empty/short return data");
        (bool registered, uint8 algo, bytes memory pubkey, bool proven) = abi.decode(ret, (bool, uint8, bytes, bool));
        assertFalse(registered);
        assertEq(algo, 0);
        assertEq(pubkey.length, 0);
        assertFalse(proven);
    }

    function test_fork_unregisteredAccountCannotMint() public onlyOnTestnetFork {
        address nobody = makeAddr("nobody-with-no-pqc-key");
        QDayReadinessBadge.Audit memory a = _audit();
        vm.prank(nobody);
        vm.expectRevert(QDayReadinessBadge.KeyNotRegistered.selector);
        badge.mint(a, new bytes(4627));
    }

    /// @dev The real ML-DSA-87 verifier must not accept an all-zero key/signature.
    function test_fork_realVerifierRejectsGarbage() public onlyOnTestnetFork {
        bytes memory pub = new bytes(2592);
        bytes memory sig = new bytes(4627);
        bytes memory message = bytes("qday garbage message");
        (bool ok, bytes memory ret) =
            VERIFY.staticcall(abi.encodeWithSignature("pqcVerify(bytes,bytes,bytes)", pub, sig, message));
        bool accepted = ok && ret.length == 32 && abi.decode(ret, (bool));
        assertFalse(accepted, "real verifier accepted a zero signature");
    }

    /// @dev Needs an account that already registered an ML-DSA-87 key WITH proof of possession on testnet.
    ///      Proves: the badge reads the genuine 2592-byte key from the real registry and the real verifier
    ///      rejects a signature that was not made by that key (BadPqcSignature, not a precompile error).
    function test_fork_registeredAccountWithWrongSignatureIsRejectedByRealVerifier() public onlyOnTestnetFork {
        address acct = vm.envOr("QDAY_REGISTERED_ACCOUNT", address(0));
        if (acct == address(0)) {
            vm.skip(true);
        }
        (bool ok, bytes memory ret) = KEY_STATUS.staticcall(abi.encodeWithSignature("pqcKeyStatus(address)", acct));
        require(ok && ret.length >= 160, "key status precompile unavailable");
        (bool registered, uint8 algo, bytes memory pubkey, bool proven) = abi.decode(ret, (bool, uint8, bytes, bool));
        if (!registered || !proven || algo != 1) {
            vm.skip(true);
        }
        assertEq(pubkey.length, 2592, "ML-DSA-87 public key must be 2592 bytes");

        QDayReadinessBadge.Audit memory a = _audit();
        bytes memory message = badge.mintMessage(acct, a);
        assertEq(message.length, 202);

        vm.prank(acct);
        vm.expectRevert(QDayReadinessBadge.BadPqcSignature.selector);
        badge.mint(a, new bytes(4627));
    }
}
