// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IEPKGuardHooks, IVersionedVaultLike, IERC20Like} from "../interfaces/IEPKGuardHooks.sol";

/// @notice The parts of an EPK vault this guard reads.
interface IVaultRulesLike {
    function isDestination(address destination) external view returns (bool);
    function assets(address token)
        external
        view
        returns (
            bool tracked,
            uint32 window,
            uint64 lastUpdate,
            uint128 maxPerWindow,
            uint128 available,
            uint128 coSignAbove
        );
}

/// @title HederaGuard
/// @notice An EPK guard for Hedera. On Hedera, money does not only move through ERC-20 calls: the network's
///         system contracts move tokens and grant allowances too (Hedera Token Service at 0x167, Hedera Account
///         Service at 0x16a). An EPK vault allowlists calls by target and selector only; this guard reads the
///         arguments of every call an AI agent's batch makes and refuses the side doors:
///         - HTS: only association with listed tokens and `transferToken` of a listed token from the vault to
///           one of the vault's own allowlisted destinations. HTS approvals, NFT approvals, `cryptoTransfer`,
///           minting, wiping, key updates — refused. The token must also be one the vault tracks: otherwise it
///           would leave through HTS without any limit.
///         - HTS answers a transfer it cannot make with a code instead of reverting, and the vault does not read
///           that code. So after the batch the guard checks that every promised transfer really left the vault.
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

    /// @notice Raised when a rule of this guard changes (2: notes per caller and vault, HTS transfers checked after the
    ///         batch, only tracked tokens through HTS). Guards are immutable: a vault upgrade does not replace them,
    ///         the owner switches to a new one through the timelock.
    uint256 public constant RULES = 2;

    /// @notice Most US cents of HBAR one batch may send, priced by the network's exchange rate.
    uint256 public immutable maxUsdCentsPerBatch;

    mapping(address => bool) public isListedToken;
    address[] internal _tokens;

    /// @dev Transfers of one token promised by the batch being validated.
    struct Promised {
        address token;
        uint256 before; // vault balance when the first of them was seen (before anything ran)
        uint256 amount;
    }

    // Notes on the batch being validated, kept per caller and vault (`_key`): anyone may call `validateFor`,
    // but a stranger only writes notes of his own.
    mapping(bytes32 => uint256) private _tinybars;
    mapping(bytes32 => Promised[]) private _promised;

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
    error NotTracked(address token);
    error TransferNotMade(address token, uint256 left, uint256 promised);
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
        _validate(_key(msg.sender, msg.sender), msg.sender, target, value, data);
    }

    function validateFor(address vault, uint256, address, address, address target, uint256 value, bytes calldata data)
        external
    {
        _validate(_key(msg.sender, vault), vault, target, value, data);
    }

    function afterBatch(uint256) external {
        _afterBatch(_key(msg.sender, msg.sender), msg.sender);
    }

    function afterBatchFor(address vault, uint256) external {
        _afterBatch(_key(msg.sender, vault), vault);
    }

    // ---------------------------------------------------------------------
    // Rules
    // ---------------------------------------------------------------------

    function _key(address caller, address vault) internal pure returns (bytes32) {
        return keccak256(abi.encode(caller, vault));
    }

    function _validate(bytes32 key, address vault, address target, uint256 value, bytes calldata data) internal {
        uint64 v = IVersionedVaultLike(vault).vaultVersion();
        if (v < MIN_VAULT_VERSION) revert VaultTooOld(v);

        if (value != 0) {
            // plain HBAR payment; the vault checks that `target` is one of its destinations
            if (data.length != 0) revert NativeWithCall(target);
            uint256 spent = _tinybars[key] + value;
            uint256 cap = _maxTinybars();
            if (spent > cap) revert HbarAboveUsdCap(spent, cap);
            _tinybars[key] = spent;
            return;
        }
        if (data.length < 4) revert UnsupportedCall(target, bytes4(0));
        bytes4 sel = bytes4(data[:4]);

        if (target == HTS) return _checkHts(key, vault, sel, data);
        if (isListedToken[target]) {
            if (sel == ERC20_TRANSFER) {
                (, uint256 amount) = abi.decode(data[4:], (address, uint256));
                _promise(key, vault, target, amount);
                return;
            }
            if (sel == ERC20_APPROVE || sel == FACADE_ASSOCIATE) return;
            revert UnsupportedCall(target, sel);
        }
        if (_isSystemContract(target)) revert SystemContractNotAllowed(target);
        revert UnsupportedCall(target, sel);
    }

    function _checkHts(bytes32 key, address vault, bytes4 sel, bytes calldata data) internal {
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
            if (!IVaultRulesLike(vault).isDestination(to)) revert RecipientNotAllowed(to);
            (bool tracked,,,,,) = IVaultRulesLike(vault).assets(token);
            if (!tracked) revert NotTracked(token);
            _promise(key, vault, token, uint256(uint64(amount)));
        } else {
            revert HtsCallNotAllowed(sel);
        }
    }

    function _promise(bytes32 key, address vault, address token, uint256 amount) internal {
        Promised[] storage list = _promised[key];
        uint256 n = list.length;
        for (uint256 i = 0; i < n; i++) {
            if (list[i].token == token) {
                list[i].amount += amount;
                return;
            }
        }
        list.push(Promised(token, IERC20Like(token).balanceOf(vault), amount));
    }

    /// @dev Everything the batch promised to pay must have left the vault.
    function _afterBatch(bytes32 key, address vault) internal {
        delete _tinybars[key];
        Promised[] storage list = _promised[key];
        uint256 n = list.length;
        for (uint256 i = 0; i < n; i++) {
            Promised memory p = list[i];
            uint256 now_ = IERC20Like(p.token).balanceOf(vault);
            uint256 left = now_ < p.before ? p.before - now_ : 0;
            if (left < p.amount) revert TransferNotMade(p.token, left, p.amount);
        }
        delete _promised[key];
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

    /// @notice HBAR (tinybars) already sent by calls of the batch a vault is validating with this guard directly.
    function pendingTinybars(address vault) external view returns (uint256) {
        return _tinybars[_key(vault, vault)];
    }

    function tokens() external view returns (address[] memory) {
        return _tokens;
    }
}
