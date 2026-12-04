// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IEPKGuardHooks, IVersionedVaultLike} from "../interfaces/IEPKGuardHooks.sol";

/// @notice The part of an EPK vault this guard reads.
interface IDestinationsLike {
    function isDestination(address destination) external view returns (bool);
}

/// @title HederaGuard
/// @notice An EPK guard for Hedera. On Hedera, money does not only move through ERC-20 calls: the network's
///         system contracts move tokens and grant allowances too (Hedera Token Service at 0x167, Hedera Account
///         Service at 0x16a). An EPK vault allowlists calls by target and selector only; this guard reads the
///         arguments of every call an AI agent's batch makes and refuses the side doors:
///         - HTS: only association with listed tokens and `transferToken` of a listed token from the vault to
///           one of the vault's own allowlisted destinations. HTS approvals, NFT approvals, `cryptoTransfer`,
///           minting, wiping, key updates — refused.
///         - Account Service: refused (an HBAR allowance would let someone spend the vault's HBAR later,
///           outside every batch and every limit).
///         - HBAR payments: capped per batch in US dollars, converted live with Hedera's own Exchange Rate
///           system contract (0x168) — no external price oracle.
///         - Listed tokens: `transfer`, `approve` (the vault checks the recipient and that the allowance is gone
///           after the batch) and the HIP-719 `associate()`. Anything else on any other contract: refused.
///         The guard never moves funds and holds no permissions; it can only refuse. Immutable after deploy.
contract HederaGuard is IEPKGuardHooks {
    // Hedera system contracts
    address public constant HTS = address(0x167);
    address public constant EXCHANGE_RATE = address(0x168);
    address public constant ACCOUNT_SERVICE = address(0x16a);

    // Hedera Token Service (0x167)
    bytes4 internal constant HTS_ASSOCIATE_TOKEN = 0x49146bde; // associateToken(address account, address token)
    bytes4 internal constant HTS_ASSOCIATE_TOKENS = 0x2e63879b; // associateTokens(address account, address[] tokens)
    bytes4 internal constant HTS_TRANSFER_TOKEN = 0xeca36917; // transferToken(address token, address from, address to, int64 amount)

    // Exchange Rate (0x168)
    bytes4 internal constant TINYCENTS_TO_TINYBARS = 0x2e3cff6a; // tinycentsToTinybars(uint256)

    // calls on a listed token (ERC-20 and the HIP-719 token facade)
    bytes4 internal constant ERC20_TRANSFER = 0xa9059cbb;
    bytes4 internal constant ERC20_APPROVE = 0x095ea7b3;
    bytes4 internal constant FACADE_ASSOCIATE = 0x0a754de6; // associate()

    /// @dev Vault 2.1.0+ calls `afterBatch` once after every batch.
    uint64 internal constant MIN_VAULT_VERSION = 20_100;

    /// @notice Most US cents of HBAR one batch may send, priced by the network's exchange rate.
    uint256 public immutable maxUsdCentsPerBatch;

    mapping(address => bool) public isListedToken;
    address[] internal _tokens;

    /// @notice HBAR (tinybars) already sent by calls of the batch being validated, per vault.
    mapping(address => uint256) public pendingTinybars;

    error VaultTooOld(uint64 version);
    error UnsupportedCall(address target, bytes4 selector);
    error HtsCallNotAllowed(bytes4 selector);
    error SystemContractNotAllowed(address target);
    error TokenNotAllowed(address token);
    error AccountNotVault(address account);
    error RecipientNotAllowed(address recipient);
    error BadAmount();
    error NativeWithCall(address target);
    error HbarAboveUsdCap(uint256 tinybars, uint256 maxTinybars);
    error ExchangeRateUnavailable();
    error BadConfig();

    event Listed(address indexed token);

    constructor(address[] memory listed, uint256 maxUsdCentsPerBatch_) {
        if (maxUsdCentsPerBatch_ == 0) revert BadConfig();
        maxUsdCentsPerBatch = maxUsdCentsPerBatch_;
        for (uint256 i = 0; i < listed.length; i++) {
            address t = listed[i];
            if (t == address(0) || isListedToken[t]) revert BadConfig();
            isListedToken[t] = true;
            _tokens.push(t);
            emit Listed(t);
        }
    }

    // ---------------------------------------------------------------------
    // Hooks
    // ---------------------------------------------------------------------

    function validate(uint256, address, address, address target, uint256 value, bytes calldata data) external {
        _validate(msg.sender, target, value, data);
    }

    function validateFor(address vault, uint256, address, address, address target, uint256 value, bytes calldata data)
        external
    {
        _validate(vault, target, value, data);
    }

    function afterBatch(uint256) external {
        delete pendingTinybars[msg.sender];
    }

    function afterBatchFor(address vault, uint256) external {
        delete pendingTinybars[vault];
    }

    // ---------------------------------------------------------------------
    // Rules
    // ---------------------------------------------------------------------

    function _validate(address vault, address target, uint256 value, bytes calldata data) internal {
        uint64 v = IVersionedVaultLike(vault).vaultVersion();
        if (v < MIN_VAULT_VERSION) revert VaultTooOld(v);

        if (value != 0) {
            // plain HBAR payment; the vault checks that `target` is one of its destinations
            if (data.length != 0) revert NativeWithCall(target);
            uint256 spent = pendingTinybars[vault] + value;
            uint256 cap = _maxTinybars();
            if (spent > cap) revert HbarAboveUsdCap(spent, cap);
            pendingTinybars[vault] = spent;
            return;
        }
        if (data.length < 4) revert UnsupportedCall(target, bytes4(0));
        bytes4 sel = bytes4(data[:4]);

        if (target == HTS) return _checkHts(vault, sel, data);
        if (isListedToken[target]) {
            if (sel == ERC20_TRANSFER || sel == ERC20_APPROVE || sel == FACADE_ASSOCIATE) return;
            revert UnsupportedCall(target, sel);
        }
        if (_isSystemContract(target)) revert SystemContractNotAllowed(target);
        revert UnsupportedCall(target, sel);
    }

    function _checkHts(address vault, bytes4 sel, bytes calldata data) internal view {
        if (sel == HTS_ASSOCIATE_TOKEN) {
            (address account, address token) = abi.decode(data[4:], (address, address));
            if (account != vault) revert AccountNotVault(account);
            if (!isListedToken[token]) revert TokenNotAllowed(token);
        } else if (sel == HTS_ASSOCIATE_TOKENS) {
            (address account, address[] memory list) = abi.decode(data[4:], (address, address[]));
            if (account != vault) revert AccountNotVault(account);
            for (uint256 i = 0; i < list.length; i++) {
                if (!isListedToken[list[i]]) revert TokenNotAllowed(list[i]);
            }
        } else if (sel == HTS_TRANSFER_TOKEN) {
            (address token, address from, address to, int64 amount) =
                abi.decode(data[4:], (address, address, address, int64));
            if (!isListedToken[token]) revert TokenNotAllowed(token);
            if (from != vault) revert AccountNotVault(from);
            if (amount <= 0) revert BadAmount();
            if (!IDestinationsLike(vault).isDestination(to)) revert RecipientNotAllowed(to);
        } else {
            revert HtsCallNotAllowed(sel);
        }
    }

    /// @dev Hedera reserves the low addresses 0x0 .. 0x3e7 for system contracts and precompiles.
    function _isSystemContract(address target) internal pure returns (bool) {
        return uint160(target) <= 0x3e7;
    }

    /// @dev Converts the dollar cap to tinybars with the network's current exchange rate (1 cent = 1e8 tinycents).
    ///      The Exchange Rate system contract's functions are not `view`, so it is called, not static-called.
    function _maxTinybars() internal returns (uint256 tinybars) {
        (bool ok, bytes memory ret) =
            EXCHANGE_RATE.call(abi.encodeWithSelector(TINYCENTS_TO_TINYBARS, maxUsdCentsPerBatch * 1e8));
        if (!ok || ret.length < 32) revert ExchangeRateUnavailable();
        tinybars = abi.decode(ret, (uint256));
        if (tinybars == 0) revert ExchangeRateUnavailable();
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    /// @notice The per-batch HBAR cap in tinybars at the current network exchange rate (read it with eth_call).
    function maxTinybarsPerBatch() external returns (uint256) {
        return _maxTinybars();
    }

    function tokens() external view returns (address[] memory) {
        return _tokens;
    }
}
