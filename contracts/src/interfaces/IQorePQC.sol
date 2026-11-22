// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice QoreChain post-quantum precompiles (testnet `qorechain-diana` only).
///         PQC Verify     -> 0x0000000000000000000000000000000000000a01
///         PQC Key Status -> 0x0000000000000000000000000000000000000a02
/// @dev    Interface copied from https://docs.qorechain.io/developer-guide/evm-precompiles (MIT).
interface IQorePQC {
    /// @param pubkey    2592-byte ML-DSA-87 public key
    /// @param signature 4627-byte ML-DSA-87 signature
    /// @param message   the signed bytes
    function pqcVerify(bytes calldata pubkey, bytes calldata signature, bytes calldata message)
        external
        view
        returns (bool valid);

    /// @return registered       true if a PQC key is registered for the account
    /// @return algorithmId      1 = ML-DSA-87
    /// @return pubkey           registered public key (empty if none)
    /// @return possessionProven true only if registered with a verified proof of possession
    function pqcKeyStatus(address account)
        external
        view
        returns (bool registered, uint8 algorithmId, bytes memory pubkey, bool possessionProven);
}
