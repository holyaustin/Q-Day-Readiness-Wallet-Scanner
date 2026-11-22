// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IQorePQC} from "./interfaces/IQorePQC.sol";

/// @title  QDayReadinessBadge
/// @notice Soulbound (ERC-5192) ERC-721 recording a 100-point post-quantum readiness audit
///         of a QoreChain account.
///
/// Trust model (what is verified on-chain vs. attested):
///   * keyBinding (35 pts)  - DERIVED ON-CHAIN. Minting requires the `pqcKeyStatus` precompile to report
///                            a registered, possession-proven ML-DSA-87 key for the minter.
///   * hybridHistory (30), kemStatus (20), hygiene (15) - ATTESTED by the minter (computed off-chain by
///                            the scanner from public chain data). The report hash is stored in `auditHash`
///                            so anyone can re-derive and compare.
///
/// Hybrid authorization: the EVM transaction is secp256k1-signed by the EVM lane (QoreChain does not put
/// ML-DSA-87 on EVM transactions). The mint therefore also requires an ML-DSA-87 signature, over a
/// domain-tagged message that binds chain id, this contract, the minter, a nonce, the scores and the
/// key hash, verified on-chain by the `pqcVerify` precompile. Both keys must authorize the mint.
///
/// Precompiles are active on testnet `qorechain-diana` (9800) only; elsewhere mint() reverts
/// with PrecompileInactive (fail closed).
contract QDayReadinessBadge is ERC721 {
    using Strings for uint256;

    // ---------------------------------------------------------------- types
    struct Audit {
        uint8 hybridHistory; // 0..30
        uint8 kemStatus; // 0..20
        uint8 hygiene; // 0..15
        bytes32 auditHash; // keccak256 of the canonical off-chain audit report
        uint64 deadline; // unix seconds; signature is void after this
    }

    struct Readiness {
        uint8 score; // 0..100, always keyBinding + attested components
        uint8 keyBinding; // always 35 (a badge cannot exist without a verified key)
        uint8 hybridHistory;
        uint8 kemStatus;
        uint8 hygiene;
        uint8 algorithmId; // 1 = ML-DSA-87
        uint64 auditedAt;
        bytes32 auditHash;
        bytes32 pubkeyHash; // keccak256 of the ML-DSA-87 key the badge is bound to
    }

    // ------------------------------------------------------------ constants
    string public constant MESSAGE_TAG = "QDAY-READINESS-BADGE-v1";
    address public constant PQC_VERIFY = address(uint160(0xa01));
    address public constant PQC_KEY_STATUS = address(uint160(0xa02));
    uint8 public constant ALGO_ML_DSA_87 = 1;
    uint8 public constant MAX_KEY_BINDING = 35;
    uint8 public constant MAX_HYBRID_HISTORY = 30;
    uint8 public constant MAX_KEM_STATUS = 20;
    uint8 public constant MAX_HYGIENE = 15;
    /// @dev ERC-5192 interface id
    bytes4 private constant _IERC5192 = 0xb45a3c0e;

    // -------------------------------------------------------------- storage
    uint256 private _lastTokenId;
    mapping(uint256 tokenId => Readiness) private _readiness;
    mapping(address owner => uint256 tokenId) public badgeOf;
    mapping(address minter => uint256) public nonces;

    // --------------------------------------------------------------- events
    /// @dev ERC-5192
    event Locked(uint256 tokenId);
    /// @dev ERC-5192 (declared for interface completeness; badges are never unlocked)
    event Unlocked(uint256 tokenId);
    event BadgeMinted(address indexed owner, uint256 indexed tokenId, uint8 score, bytes32 auditHash, bytes32 pubkeyHash);
    event BadgeRefreshed(address indexed owner, uint256 indexed tokenId, uint8 score, bytes32 auditHash, bytes32 pubkeyHash);

    // --------------------------------------------------------------- errors
    error Soulbound();
    error PrecompileInactive(address precompile);
    error KeyNotRegistered();
    error KeyNotMlDsa87(uint8 algorithmId);
    error KeyPossessionNotProven();
    error SignatureExpired(uint64 deadline, uint256 currentTime);
    error ComponentOutOfRange(uint8 component, uint8 value, uint8 max); // 1=hybrid 2=kem 3=hygiene
    error BadPqcSignature();
    error AlreadyHasBadge(uint256 tokenId);
    error NoBadge();

    constructor() ERC721("Q-Day Readiness Badge", "QDAY") {}

    // ------------------------------------------------------------ mint API
    /// @notice The exact bytes the minter must sign with their ML-DSA-87 key.
    ///         Reads the minter's registered key and current nonce from chain state.
    function mintMessage(address minter, Audit calldata a) external view returns (bytes memory) {
        bytes memory pubkey = _requireMlDsaKey(minter);
        return _message(minter, keccak256(pubkey), a, nonces[minter]);
    }

    /// @notice Mint the caller's badge. One live badge per address.
    /// @param mldsaSignature 4627-byte ML-DSA-87 signature over `mintMessage(msg.sender, a)`.
    function mint(Audit calldata a, bytes calldata mldsaSignature) external returns (uint256 tokenId) {
        uint256 existing = badgeOf[msg.sender];
        if (existing != 0) revert AlreadyHasBadge(existing);

        bytes32 pkHash = _authenticate(msg.sender, a, mldsaSignature);

        tokenId = ++_lastTokenId;
        uint8 score = _store(tokenId, a, pkHash);
        badgeOf[msg.sender] = tokenId;

        _mint(msg.sender, tokenId);
        emit Locked(tokenId);
        emit BadgeMinted(msg.sender, tokenId, score, a.auditHash, pkHash);
    }

    /// @notice Re-audit: overwrite the caller's badge data (same tokenId). Needs a fresh signature
    ///         (the nonce changed after the previous mint/refresh).
    function refresh(Audit calldata a, bytes calldata mldsaSignature) external {
        uint256 tokenId = badgeOf[msg.sender];
        if (tokenId == 0) revert NoBadge();

        bytes32 pkHash = _authenticate(msg.sender, a, mldsaSignature);
        uint8 score = _store(tokenId, a, pkHash);
        emit BadgeRefreshed(msg.sender, tokenId, score, a.auditHash, pkHash);
    }

    /// @notice Holder can destroy their own badge (soulbound tokens are burnable by the holder only).
    function burn() external {
        uint256 tokenId = badgeOf[msg.sender];
        if (tokenId == 0) revert NoBadge();
        delete badgeOf[msg.sender];
        delete _readiness[tokenId];
        _burn(tokenId);
    }

    // ---------------------------------------------------------------- views
    function readinessOf(address owner_) external view returns (Readiness memory) {
        uint256 tokenId = badgeOf[owner_];
        if (tokenId == 0) revert NoBadge();
        return _readiness[tokenId];
    }

    function readiness(uint256 tokenId) external view returns (Readiness memory) {
        _requireOwned(tokenId);
        return _readiness[tokenId];
    }

    /// @dev ERC-5192
    function locked(uint256 tokenId) external view returns (bool) {
        _requireOwned(tokenId);
        return true;
    }

    function supportsInterface(bytes4 interfaceId) public view override returns (bool) {
        return interfaceId == _IERC5192 || super.supportsInterface(interfaceId);
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        Readiness memory r = _readiness[tokenId];
        string memory tier = _tier(r.score);

        string memory svg = string.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 400">',
            '<rect width="400" height="400" fill="#0b0b1a"/>',
            '<text x="200" y="140" fill="#8be9fd" font-size="26" text-anchor="middle" font-family="monospace">Q-Day Readiness</text>',
            '<text x="200" y="240" fill="#f8f8f2" font-size="80" text-anchor="middle" font-family="monospace">',
            uint256(r.score).toString(),
            '</text><text x="200" y="295" fill="#50fa7b" font-size="22" text-anchor="middle" font-family="monospace">',
            tier,
            "</text></svg>"
        );

        string memory head = string.concat(
            '{"name":"Q-Day Readiness Badge #',
            tokenId.toString(),
            '","description":"Soulbound post-quantum readiness audit of a QoreChain account. ',
            'ML-DSA-87 key binding is verified on-chain; other components are attested by the holder.",'
        );
        string memory json = string.concat(
            head,
            '"image":"data:image/svg+xml;base64,',
            Base64.encode(bytes(svg)),
            '",',
            '"attributes":',
            _attributes(r),
            "}"
        );
        return string.concat("data:application/json;base64,", Base64.encode(bytes(json)));
    }

    // ------------------------------------------------------- soulbound rules
    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        address from = _ownerOf(tokenId);
        // allow mint (from == 0) and burn (to == 0) only
        if (from != address(0) && to != address(0)) revert Soulbound();
        return super._update(to, tokenId, auth);
    }

    function approve(address, uint256) public pure override {
        revert Soulbound();
    }

    function setApprovalForAll(address, bool) public pure override {
        revert Soulbound();
    }

    // ------------------------------------------------------------- internals
    function _authenticate(address minter, Audit calldata a, bytes calldata sig)
        internal
        returns (bytes32 pubkeyHash)
    {
        bytes memory pubkey = _requireMlDsaKey(minter);
        if (block.timestamp > a.deadline) revert SignatureExpired(a.deadline, block.timestamp);
        _checkRange(a);

        pubkeyHash = keccak256(pubkey);
        uint256 n = nonces[minter];
        if (!_verify(pubkey, sig, _message(minter, pubkeyHash, a, n))) revert BadPqcSignature();
        nonces[minter] = n + 1;
    }

    function _requireMlDsaKey(address account) internal view returns (bytes memory pubkey) {
        bool registered;
        uint8 algo;
        bool proven;
        (registered, algo, pubkey, proven) = _keyStatus(account);
        if (!registered || pubkey.length == 0) revert KeyNotRegistered();
        if (algo != ALGO_ML_DSA_87) revert KeyNotMlDsa87(algo);
        if (!proven) revert KeyPossessionNotProven();
    }

    function _checkRange(Audit calldata a) internal pure {
        if (a.hybridHistory > MAX_HYBRID_HISTORY) revert ComponentOutOfRange(1, a.hybridHistory, MAX_HYBRID_HISTORY);
        if (a.kemStatus > MAX_KEM_STATUS) revert ComponentOutOfRange(2, a.kemStatus, MAX_KEM_STATUS);
        if (a.hygiene > MAX_HYGIENE) revert ComponentOutOfRange(3, a.hygiene, MAX_HYGIENE);
    }

    function _store(uint256 tokenId, Audit calldata a, bytes32 pubkeyHash) internal returns (uint8 score) {
        score = MAX_KEY_BINDING + a.hybridHistory + a.kemStatus + a.hygiene;
        _readiness[tokenId] = Readiness({
            score: score,
            keyBinding: MAX_KEY_BINDING,
            hybridHistory: a.hybridHistory,
            kemStatus: a.kemStatus,
            hygiene: a.hygiene,
            algorithmId: ALGO_ML_DSA_87,
            auditedAt: uint64(block.timestamp),
            auditHash: a.auditHash,
            pubkeyHash: pubkeyHash
        });
    }

    /// @dev 202 bytes: tag(23) | chainid(32) | this(20) | minter(20) | nonce(32)
    ///      | hybrid(1) | kem(1) | hygiene(1) | pubkeyHash(32) | auditHash(32) | deadline(8)
    function _message(address minter, bytes32 pubkeyHash, Audit calldata a, uint256 nonce)
        internal
        view
        returns (bytes memory)
    {
        bytes memory head = abi.encodePacked(MESSAGE_TAG, block.chainid, address(this), minter, nonce);
        bytes memory tail =
            abi.encodePacked(a.hybridHistory, a.kemStatus, a.hygiene, pubkeyHash, a.auditHash, a.deadline);
        return bytes.concat(head, tail);
    }

    /// @dev Raw staticcall with strict length checks: an inactive precompile address "succeeds" with
    ///      empty data on QoreChain, which must never be read as a valid answer (fail closed).
    function _keyStatus(address account)
        internal
        view
        returns (bool registered, uint8 algorithmId, bytes memory pubkey, bool possessionProven)
    {
        (bool ok, bytes memory ret) =
            PQC_KEY_STATUS.staticcall(abi.encodeWithSelector(IQorePQC.pqcKeyStatus.selector, account));
        if (!ok || ret.length < 160) revert PrecompileInactive(PQC_KEY_STATUS);
        (registered, algorithmId, pubkey, possessionProven) = abi.decode(ret, (bool, uint8, bytes, bool));
    }

    function _verify(bytes memory pubkey, bytes calldata sig, bytes memory message) internal view returns (bool) {
        (bool ok, bytes memory ret) =
            PQC_VERIFY.staticcall(abi.encodeWithSelector(IQorePQC.pqcVerify.selector, pubkey, sig, message));
        if (!ok || ret.length != 32) revert PrecompileInactive(PQC_VERIFY);
        return abi.decode(ret, (bool));
    }

    function _tier(uint8 score) internal pure returns (string memory) {
        if (score >= 90) return "Q-READY";
        if (score >= 70) return "Q-AWARE";
        if (score >= 40) return "Q-EXPOSED";
        return "Q-VULNERABLE";
    }

    function _attributes(Readiness memory r) internal pure returns (string memory) {
        string memory a = string.concat(
            '[{"trait_type":"Score","value":',
            uint256(r.score).toString(),
            "},",
            '{"trait_type":"Tier","value":"',
            _tier(r.score),
            '"},'
        );
        string memory b = string.concat(
            '{"trait_type":"ML-DSA-87 Key Binding","value":',
            uint256(r.keyBinding).toString(),
            "},",
            '{"trait_type":"Hybrid Signature History","value":',
            uint256(r.hybridHistory).toString(),
            "},"
        );
        string memory c = string.concat(
            '{"trait_type":"ML-KEM-1024 Encryption","value":',
            uint256(r.kemStatus).toString(),
            "},",
            '{"trait_type":"Testnet Hygiene","value":',
            uint256(r.hygiene).toString(),
            "}]"
        );
        return string.concat(a, b, c);
    }
}
