// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice LOCAL-ONLY stand-ins for the two QoreChain precompiles (0x...0a01 / 0x...0a02).
///
/// A local Foundry/anvil EVM has no QoreChain precompiles, so the unit tests etch these contracts at the
/// precompile addresses. They are the ONLY test doubles in this project: the badge contract, OpenZeppelin's
/// ERC-721, soulbound rules, nonces, deadlines and tokenURI all run for real.
///
/// The stand-in "signature" is keccak256(pubkey || message): it is NOT post-quantum cryptography. It only
/// lets tests prove that the badge contract (a) asks the verifier about the right key and the right bytes
/// and (b) enforces the result. The genuine ML-DSA-87 verifier and key registry are exercised by
/// test/fork/*.t.sol against the live testnet.
contract PqcKeyStatusStandIn {
    struct Key {
        bool registered;
        uint8 algorithmId;
        bytes pubkey;
        bool proven;
    }

    mapping(address => Key) internal _keys;

    function setKey(address account, bool registered, uint8 algorithmId, bytes calldata pubkey, bool proven) external {
        Key storage k = _keys[account];
        k.registered = registered;
        k.algorithmId = algorithmId;
        k.pubkey = pubkey;
        k.proven = proven;
    }

    function pqcKeyStatus(address account)
        external
        view
        returns (bool registered, uint8 algorithmId, bytes memory pubkey, bool possessionProven)
    {
        Key storage k = _keys[account];
        return (k.registered, k.algorithmId, k.pubkey, k.proven);
    }
}

contract PqcVerifyStandIn {
    function pqcVerify(bytes calldata pubkey, bytes calldata signature, bytes calldata message)
        external
        pure
        returns (bool)
    {
        return keccak256(signature) == keccak256(abi.encodePacked(keccak256(abi.encodePacked(pubkey, message))));
    }
}
