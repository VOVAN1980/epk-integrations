// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IEPKGuardHooks, IVersionedVaultLike, IChainlinkFeed, IERC20Like} from "../interfaces/IEPKGuardHooks.sol";

/// @title EPK Uniswap Guard — safe Universal Router swaps for AI agents and trading bots
/// @notice An immutable rule set an EPK vault consults before an agent's batch runs, and once more after it.
///         It reads every command inside a Uniswap Universal Router call (router release 2.1.x) and lets
///         through only what cannot lose the vault's money:
///
///         - `execute(commands, inputs, deadline)` on a configured router, with a short deadline and no
///           native coin; only the commands V2_SWAP_EXACT_IN/OUT, V3_SWAP_EXACT_IN/OUT and V4_SWAP;
///           no "allow revert" flag, no sub-plans, no sweeps, transfers, payments or Permit2 signatures;
///         - every swap: the vault pays (`payerIsUser`) and the vault receives (`MSG_SENDER` or the vault
///           itself), every token on the path is listed, the amount is within the per-trade cap, and the
///           promised result is no worse than the Chainlink fair price minus `maxSlippageBps`;
///         - inside V4_SWAP only the actions SWAP_EXACT_IN(_SINGLE), SWAP_EXACT_OUT(_SINGLE), SETTLE_ALL
///           and TAKE_ALL (pay from and take to the vault); every pool's hook must be none or listed;
///         - token approvals only to Permit2, and Permit2 allowances only to a configured router, capped
///           and expiring soon; other Permit2 functions are refused;
///         - `deposit()` on the wrapped native token passes (wrapping, booked like a trade);
///         - plain transfers pass (the vault checks recipients and limits) except to the routers, Permit2,
///           the v4 PoolManager or the wrapped native token, where anyone could take them or they are lost.
///
///         After the batch it checks the REAL result: every token a swap touched must end with at least the
///         guaranteed net change (minimum outputs in, maximum inputs out).
///
///         A batch never buys back what it has sold. The vault charges a batch's NET outflow, so trades there and
///         back would cost the daily limit only their loss, and a stolen key could turn the whole limit into
///         slippage. One way, a trade is charged in full.
///
///         A batch as a whole may lose no more than one swap may. Otherwise a route cut into steps would lose
///         `maxSlippageBps` on every step, while the tokens in between cost no limit at all.
///
///         Addresses are only accepted where a word starts, so a ThreatFeedGuard next to this guard sees them.
///         (Tokens packed inside a V3 path it cannot see; this guard's own list covers them.)
///
///         It can only refuse: it holds no permissions and never moves funds. Nothing can be changed after
///         deployment; new rules are a new guard, switched in through the vault's timelock.
contract UniswapGuard is IEPKGuardHooks {
    using SafeCast for uint256;

    // ------------------------------------------------------------------ configuration types

    struct TokenInit {
        address token;
        address feed; // Chainlink-compatible price feed; all feeds in the same quote currency (e.g. USD)
        uint32 maxAge; // seconds: an older answer is stale
        uint256 maxAmountIn; // largest amount of this token one swap may spend
        uint128 minPrice; // sanity bounds for the feed answer (feed decimals)
        uint128 maxPrice;
    }

    struct TokenConfig {
        address feed;
        uint8 tokenDecimals;
        uint8 feedDecimals;
        uint32 maxAge;
        uint256 maxAmountIn;
        uint128 minPrice;
        uint128 maxPrice;
    }

    struct Config {
        address[] routers; // Universal Router 2.1.x deployments
        address permit2;
        address poolManager; // Uniswap v4 PoolManager
        address wrappedNative; // e.g. WETH; tokens sent to it are lost (address(0) if none)
        uint256 maxSlippageBps;
        uint256 maxDeadline; // seconds
        address[] hooks; // v4 hooks pools may use besides "no hook"
        TokenInit[] tokens;
    }

    /// @dev One token a swap in the current batch touched, for the after-batch balance check.
    struct Pending {
        address token; // NATIVE = address(0), only ever wrapped here
        uint256 before; // vault balance when the batch's first swap was seen (before anything ran)
        int256 minDelta; // guaranteed net change: + minimum outputs, - maximum inputs, and wraps
        int256 traded; // the part of `minDelta` that comes from swaps
        bool sold; // a swap of this batch pays with it: no later swap may buy it back
    }

    /// @dev Swap facts extracted from one command or v4 action.
    struct Swap {
        address tokenIn;
        address tokenOut;
        bool exactIn;
        uint256 amount; // exact-in: amount in; exact-out: amount out
        uint256 limit; // exact-in: minimum out; exact-out: maximum in
    }

    // Uniswap v4 types as encoded by Universal Router 2.1.x (v4-periphery IV4Router with minHopPriceX36)
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    struct PathKey {
        address intermediateCurrency;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
        bytes hookData;
    }

    struct V4ExactInSingle {
        PoolKey poolKey;
        bool zeroForOne;
        uint128 amountIn;
        uint128 amountOutMinimum;
        uint256 minHopPriceX36;
        bytes hookData;
    }

    struct V4ExactIn {
        address currencyIn;
        PathKey[] path;
        uint256[] minHopPriceX36;
        uint128 amountIn;
        uint128 amountOutMinimum;
    }

    struct V4ExactOutSingle {
        PoolKey poolKey;
        bool zeroForOne;
        uint128 amountOut;
        uint128 amountInMaximum;
        uint256 minHopPriceX36;
        bytes hookData;
    }

    struct V4ExactOut {
        address currencyOut;
        PathKey[] path;
        uint256[] minHopPriceX36;
        uint128 amountOut;
        uint128 amountInMaximum;
    }

    // ------------------------------------------------------------------ constants

    uint64 public constant MIN_VAULT_VERSION = 20_100; // vault 2.1.0+ calls afterBatch
    uint256 public constant MAX_SLIPPAGE_BPS = 1_000; // 10 %
    /// @notice Raised when a rule of this guard changes (2: a batch never buys back what it has sold, and loses no more
    ///         than one swap may). Guards are immutable: a vault upgrade does not replace them, the owner switches to a
    ///         new one through the timelock.
    uint256 public constant RULES = 2;
    uint256 public constant MAX_COMMANDS = 8;
    uint256 public constant MAX_V4_ACTIONS = 8;
    uint256 public constant MAX_V2_PATH = 4; // tokens
    uint256 public constant MAX_HOPS = 3; // V3 and V4
    address public constant NATIVE = address(0);
    uint256 private constant BPS = 10_000;
    uint256 private constant V3_ADDR = 20;
    uint256 private constant V3_HOP = 23; // address + uint24 fee

    // Universal Router recipient flag: "the caller", i.e. the vault
    address private constant MSG_SENDER = address(1);

    // Universal Router commands (contracts/libraries/Commands.sol)
    uint8 private constant FLAG_ALLOW_REVERT = 0x80;
    uint8 private constant V3_SWAP_EXACT_IN = 0x00;
    uint8 private constant V3_SWAP_EXACT_OUT = 0x01;
    uint8 private constant V2_SWAP_EXACT_IN = 0x08;
    uint8 private constant V2_SWAP_EXACT_OUT = 0x09;
    uint8 private constant V4_SWAP = 0x10;

    // v4-periphery actions (src/libraries/Actions.sol)
    uint8 private constant SWAP_EXACT_IN_SINGLE = 0x06;
    uint8 private constant SWAP_EXACT_IN = 0x07;
    uint8 private constant SWAP_EXACT_OUT_SINGLE = 0x08;
    uint8 private constant SWAP_EXACT_OUT = 0x09;
    uint8 private constant SETTLE_ALL = 0x0c;
    uint8 private constant TAKE_ALL = 0x0f;

    bytes4 private constant UR_EXECUTE = 0x3593564c; // execute(bytes,bytes[],uint256)
    bytes4 private constant PERMIT2_APPROVE = 0x87517c45; // approve(address,address,uint160,uint48)

    // ERC-20 calls the vault inspects itself
    bytes4 private constant SEL_TRANSFER = 0xa9059cbb;
    bytes4 private constant SEL_TRANSFER_FROM = 0x23b872dd;
    bytes4 private constant SEL_APPROVE = 0x095ea7b3;
    bytes4 private constant SEL_INCREASE_ALLOWANCE = 0x39509351;
    bytes4 private constant SEL_SET_APPROVAL_FOR_ALL = 0xa22cb465;
    bytes4 private constant SEL_DEPOSIT = 0xd0e30db0; // deposit() of the wrapped native token

    // ------------------------------------------------------------------ state (set once)

    address public immutable permit2;
    address public immutable poolManager;
    address public immutable wrappedNative;
    uint256 public immutable maxSlippageBps;
    uint256 public immutable maxDeadline;

    mapping(address => bool) public isRouter;
    mapping(address => bool) public isHookAllowed;
    mapping(address => TokenConfig) private _tokens;
    address[] private _routerList;
    address[] private _hookList;
    address[] private _tokenList;

    mapping(bytes32 => Pending[]) private _pending;

    // ------------------------------------------------------------------ errors

    error BadConfig();
    error UnsupportedCall(address target, bytes4 selector);
    error UnsupportedCommand(uint8 command);
    error UnsupportedV4Action(uint8 action);
    error BadCommands();
    error AllowRevertNotAllowed();
    error NativeNotAllowed();
    error VaultTooOld(uint64 version);
    error ApproveToNonPermit2(address spender);
    error Permit2ToNonRouter(address spender);
    error TokenNotAllowed(address token);
    error HookNotAllowed(address hooks);
    error RecipientNotVault(address recipient);
    error PayerNotVault();
    error BadDeadline(uint256 deadline);
    error BadPath();
    error BadAmount();
    error AmountTooLarge(address token, uint256 amount, uint256 max);
    error PriceTooLow(uint256 minimumOut, uint256 required);
    error PriceTooHigh(uint256 maximumIn, uint256 allowed);
    error StalePrice(address token);
    error BadPrice(address token);
    error BalanceCheckFailed(address token, int256 actual, int256 required);
    error RecipientNotAllowed(address recipient);
    error BuysBackWhatItSold(address token);
    error BatchLosesTooMuch(uint256 paid, uint256 got);
    error BadEncoding();

    // ------------------------------------------------------------------ setup

    // slither-disable-next-line calls-loop
    constructor(Config memory c) {
        if (c.maxSlippageBps == 0 || c.maxSlippageBps > MAX_SLIPPAGE_BPS) revert BadConfig();
        if (c.maxDeadline < 30 || c.maxDeadline > 1 days) revert BadConfig();
        if (c.routers.length == 0 || c.tokens.length < 2) revert BadConfig();
        if (c.permit2.code.length == 0 || c.poolManager.code.length == 0) revert BadConfig();
        permit2 = c.permit2;
        poolManager = c.poolManager;
        wrappedNative = c.wrappedNative;
        maxSlippageBps = c.maxSlippageBps;
        maxDeadline = c.maxDeadline;

        for (uint256 i = 0; i < c.routers.length; i++) {
            address r = c.routers[i];
            if (r.code.length == 0 || isRouter[r] || r == c.permit2 || r == c.poolManager) revert BadConfig();
            isRouter[r] = true;
            _routerList.push(r);
        }
        for (uint256 i = 0; i < c.hooks.length; i++) {
            address h = c.hooks[i];
            if (h == address(0) || h.code.length == 0 || isHookAllowed[h]) revert BadConfig();
            isHookAllowed[h] = true;
            _hookList.push(h);
        }
        for (uint256 i = 0; i < c.tokens.length; i++) {
            TokenInit memory t = c.tokens[i];
            if (
                t.token.code.length == 0 || t.feed.code.length == 0 || _tokens[t.token].feed != address(0)
                    || isRouter[t.token] || t.token == c.permit2 || t.token == c.poolManager || t.maxAge == 0
                    || t.maxAmountIn == 0 || t.maxPrice == 0 || t.minPrice >= t.maxPrice
            ) revert BadConfig();
            uint8 td = IERC20Like(t.token).decimals();
            uint8 fd = IChainlinkFeed(t.feed).decimals();
            if (td > 24 || fd > 18) revert BadConfig();
            _tokens[t.token] = TokenConfig(t.feed, td, fd, t.maxAge, t.maxAmountIn, t.minPrice, t.maxPrice);
            _tokenList.push(t.token);
        }
        if (c.wrappedNative != address(0) && _tokens[c.wrappedNative].feed == address(0)) revert BadConfig();
    }

    // ------------------------------------------------------------------ views

    function routers() external view returns (address[] memory) {
        return _routerList;
    }

    function hooks() external view returns (address[] memory) {
        return _hookList;
    }

    function tokens() external view returns (address[] memory) {
        return _tokenList;
    }

    function tokenConfig(address token) external view returns (TokenConfig memory) {
        return _tokens[token];
    }

    /// @notice Fair price of `token` in 18 decimals of the feeds' quote currency (reverts if unusable).
    function price(address token) external view returns (uint256) {
        return _price(token);
    }

    /// @notice Smallest acceptable output of an exact-input swap right now.
    function minimumOut(address tokenIn, address tokenOut, uint256 amountIn) external view returns (uint256) {
        return _minOut(tokenIn, tokenOut, amountIn);
    }

    /// @notice Largest acceptable input of an exact-output swap right now.
    function maximumIn(address tokenIn, address tokenOut, uint256 amountOut) external view returns (uint256) {
        return _maxIn(tokenIn, tokenOut, amountOut);
    }

    // ------------------------------------------------------------------ guard hooks (EPK IEPKGuard)

    function validate(uint256, address, address, address target, uint256 value, bytes calldata data) external {
        _validate(msg.sender, msg.sender, target, value, data);
    }

    function validateFor(address vault, uint256, address, address, address target, uint256 value, bytes calldata data)
        external
    {
        _validate(msg.sender, vault, target, value, data);
    }

    function afterBatch(uint256) external {
        _afterBatch(msg.sender, msg.sender);
    }

    function afterBatchFor(address vault, uint256) external {
        _afterBatch(msg.sender, vault);
    }

    // ------------------------------------------------------------------ call rules

    function _validate(address caller, address vault, address target, uint256 value, bytes calldata data) internal {
        if (isRouter[target]) {
            if (value != 0) revert NativeNotAllowed();
            _requireVersion(vault);
            _checkRouterCall(_pending[_key(caller, vault)], vault, target, data);
            return;
        }
        if (target == permit2) {
            if (value != 0) revert NativeNotAllowed();
            _checkPermit2Call(data);
            return;
        }
        if (data.length < 4) {
            // a plain native transfer: the vault checks its destination and limits. Not to the router,
            // Permit2 or PoolManager (anyone can take it) and not to the wrapped native token (a wrap
            // could hide a short swap output from the after-batch check).
            if (target == poolManager || target == wrappedNative) revert RecipientNotAllowed(target);
            return;
        }
        bytes4 sel = bytes4(data[:4]);
        if (sel == SEL_DEPOSIT && target == wrappedNative) {
            // both sides are expected after the batch, so a wrap hides no short swap
            _requireVersion(vault);
            Pending[] storage list = _pending[_key(caller, vault)];
            _add(list, vault, NATIVE, -value.toInt256(), 0, false);
            _add(list, vault, wrappedNative, value.toInt256(), 0, false);
            return;
        }
        if (target == poolManager) revert UnsupportedCall(target, sel);
        if (sel == SEL_TRANSFER || sel == SEL_TRANSFER_FROM) {
            address to = sel == SEL_TRANSFER ? abi.decode(data[4:], (address)) : _secondAddress(data[4:]);
            if (isRouter[to] || to == permit2 || to == poolManager || to == wrappedNative) {
                revert RecipientNotAllowed(to);
            }
            return;
        }
        if (sel == SEL_SET_APPROVAL_FOR_ALL) return; // the vault refuses every non-zero one itself
        if (sel == SEL_APPROVE || sel == SEL_INCREASE_ALLOWANCE) {
            (address spender, uint256 amount) = abi.decode(data[4:], (address, uint256));
            if (amount == 0) return; // resetting an allowance is always safe
            if (spender != permit2) revert ApproveToNonPermit2(spender);
            _requireListed(target);
            return;
        }
        revert UnsupportedCall(target, sel);
    }

    /// @dev Notes on a batch are cleared by `afterBatch`, which older vaults never call.
    function _requireVersion(address vault) internal view {
        uint64 v = IVersionedVaultLike(vault).vaultVersion();
        if (v < MIN_VAULT_VERSION) revert VaultTooOld(v);
    }

    /// @dev Permit2 holds the token allowance; it may only pass it on to a configured Universal Router,
    ///      for a listed token, capped, expiring soon. (A vault cannot sign Permit2 permits, so
    ///      `permit` / `transferFrom` / `lockdown` / `invalidateNonces` are refused.)
    // slither-disable-next-line timestamp
    function _checkPermit2Call(bytes calldata data) internal view {
        bytes4 sel = data.length < 4 ? bytes4(0) : bytes4(data[:4]);
        if (sel != PERMIT2_APPROVE) revert UnsupportedCall(permit2, sel);
        (address token, address spender, uint160 amount, uint48 expiration) =
            abi.decode(data[4:], (address, address, uint160, uint48));
        if (amount == 0) return; // revoking is always safe
        if (!isRouter[spender]) revert Permit2ToNonRouter(spender);
        _requireMaxIn(token, amount);
        // expiration 0 means "this block only" in Permit2
        if (expiration != 0 && (expiration < block.timestamp || expiration > block.timestamp + maxDeadline)) {
            revert BadDeadline(expiration);
        }
    }

    function _checkRouterCall(Pending[] storage list, address vault, address router, bytes calldata data) internal {
        bytes4 sel = data.length < 4 ? bytes4(0) : bytes4(data[:4]);
        if (sel != UR_EXECUTE) revert UnsupportedCall(router, sel); // execute without a deadline included
        (bytes memory commands, bytes[] memory inputs, uint256 deadline) =
            abi.decode(data[4:], (bytes, bytes[], uint256));
        _checkDeadline(deadline);
        uint256 n = commands.length;
        if (n == 0 || n > MAX_COMMANDS || n != inputs.length) revert BadCommands();
        _requireAlignedInputs(data[4:], n);
        for (uint256 i = 0; i < n; i++) {
            uint8 command = uint8(commands[i]);
            if (command & FLAG_ALLOW_REVERT != 0) revert AllowRevertNotAllowed();
            if (command == V3_SWAP_EXACT_IN || command == V3_SWAP_EXACT_OUT) {
                _checkAndRecord(list, vault, _decodeV3(vault, command == V3_SWAP_EXACT_IN, inputs[i]));
            } else if (command == V2_SWAP_EXACT_IN || command == V2_SWAP_EXACT_OUT) {
                _checkAndRecord(list, vault, _decodeV2(vault, command == V2_SWAP_EXACT_IN, inputs[i]));
            } else if (command == V4_SWAP) {
                _checkV4(list, vault, inputs[i]);
            } else {
                revert UnsupportedCommand(command);
            }
        }
    }

    /// @dev `inputs` and each of its elements must start on a word boundary.
    function _requireAlignedInputs(bytes calldata args, uint256 n) internal pure {
        uint256 at = uint256(bytes32(args[32:64])); // where `inputs` starts
        if (at % 32 != 0) revert BadEncoding();
        for (uint256 i = 0; i < n; i++) {
            uint256 word = at + 32 + 32 * i;
            if (uint256(bytes32(args[word:word + 32])) % 32 != 0) revert BadEncoding();
        }
    }

    function _requireCanonical(bytes memory canonical, bytes memory given) internal pure {
        if (keccak256(canonical) != keccak256(given)) revert BadEncoding();
    }

    // ------------------------------------------------------------------ V2 / V3 commands

    /// @dev (address recipient, uint256 amount, uint256 limit, address[] path, bool payerIsUser, uint256[] minHopPriceX36)
    function _decodeV2(address vault, bool exactIn, bytes memory input) internal view returns (Swap memory s) {
        (address recipient, uint256 amount, uint256 limit, address[] memory path, bool payerIsUser) =
            abi.decode(input, (address, uint256, uint256, address[], bool));
        _checkEnds(vault, recipient, payerIsUser);
        (,,, uint256 at) = abi.decode(input, (uint256, uint256, uint256, uint256)); // where the path starts
        if (at % 32 != 0) revert BadEncoding();
        uint256 n = path.length;
        if (n < 2 || n > MAX_V2_PATH) revert BadPath();
        for (uint256 i = 0; i < n; i++) {
            _requireListed(path[i]);
        }
        s = Swap(path[0], path[n - 1], exactIn, amount, limit);
    }

    /// @dev (address recipient, uint256 amount, uint256 limit, bytes path, bool payerIsUser, uint256[] minHopPriceX36);
    ///      exact-output paths are encoded from the output token back to the input token.
    function _decodeV3(address vault, bool exactIn, bytes memory input) internal view returns (Swap memory s) {
        (address recipient, uint256 amount, uint256 limit, bytes memory path, bool payerIsUser) =
            abi.decode(input, (address, uint256, uint256, bytes, bool));
        _checkEnds(vault, recipient, payerIsUser);
        (address first, address last) = _v3Path(path);
        s = exactIn ? Swap(first, last, true, amount, limit) : Swap(last, first, false, amount, limit);
    }

    function _checkEnds(address vault, address recipient, bool payerIsUser) internal pure {
        if (recipient != MSG_SENDER && recipient != vault) revert RecipientNotVault(recipient);
        if (!payerIsUser) revert PayerNotVault(); // never spend whatever the router happens to hold
    }

    /// @dev V3 path: token (20) | fee (3) | token (20) | ... ; every token must be listed.
    function _v3Path(bytes memory path) internal view returns (address first, address last) {
        uint256 len = path.length;
        if (len < V3_ADDR + V3_HOP || (len - V3_ADDR) % V3_HOP != 0) revert BadPath();
        uint256 hops = (len - V3_ADDR) / V3_HOP;
        if (hops > MAX_HOPS) revert BadPath();
        for (uint256 i = 0; i <= hops; i++) {
            address t = _addressAt(path, i * V3_HOP);
            _requireListed(t);
            if (i == 0) first = t;
            if (i == hops) last = t;
        }
    }

    // slither-disable-start assembly
    // assembly: a read-only, memory-safe 20-byte load; offset + 20 <= b.length is guaranteed by the
    // caller's length check.
    function _addressAt(bytes memory b, uint256 offset) internal pure returns (address a) {
        assembly ("memory-safe") {
            a := shr(96, mload(add(add(b, 32), offset)))
        }
    }
    // slither-disable-end assembly

    // ------------------------------------------------------------------ V4_SWAP

    /// @dev V4_SWAP input: abi.encode(bytes actions, bytes[] params). Swaps go through the PoolManager;
    ///      the only way value can enter or leave is SETTLE_ALL (the vault pays its debt through Permit2)
    ///      and TAKE_ALL (the vault receives its credit). The PoolManager reverts the whole call if any
    ///      delta is left open, so with these actions every output ends in the vault.
    function _checkV4(Pending[] storage list, address vault, bytes memory input) internal {
        (bytes memory actions, bytes[] memory params) = abi.decode(input, (bytes, bytes[]));
        uint256 n = actions.length;
        if (n == 0 || n > MAX_V4_ACTIONS || n != params.length) revert BadCommands();
        _requireCanonical(abi.encode(actions, params), input);
        for (uint256 i = 0; i < n; i++) {
            uint8 action = uint8(actions[i]);
            if (action == SWAP_EXACT_IN_SINGLE) {
                V4ExactInSingle memory p = abi.decode(params[i], (V4ExactInSingle));
                _requireCanonical(abi.encode(p), params[i]);
                (address tin, address tout) = _v4Single(p.poolKey, p.zeroForOne);
                _checkAndRecord(list, vault, Swap(tin, tout, true, p.amountIn, p.amountOutMinimum));
            } else if (action == SWAP_EXACT_OUT_SINGLE) {
                V4ExactOutSingle memory p = abi.decode(params[i], (V4ExactOutSingle));
                _requireCanonical(abi.encode(p), params[i]);
                (address tin, address tout) = _v4Single(p.poolKey, p.zeroForOne);
                _checkAndRecord(list, vault, Swap(tin, tout, false, p.amountOut, p.amountInMaximum));
            } else if (action == SWAP_EXACT_IN) {
                V4ExactIn memory p = abi.decode(params[i], (V4ExactIn));
                _requireCanonical(abi.encode(p), params[i]);
                address tout = _v4Path(p.currencyIn, p.path, true);
                _checkAndRecord(list, vault, Swap(p.currencyIn, tout, true, p.amountIn, p.amountOutMinimum));
            } else if (action == SWAP_EXACT_OUT) {
                V4ExactOut memory p = abi.decode(params[i], (V4ExactOut));
                _requireCanonical(abi.encode(p), params[i]);
                address tin = _v4Path(p.currencyOut, p.path, false);
                _checkAndRecord(list, vault, Swap(tin, p.currencyOut, false, p.amountOut, p.amountInMaximum));
            } else if (action == SETTLE_ALL || action == TAKE_ALL) {
                // (Currency currency, uint256 maxAmount | minAmount): from / to msgSender, i.e. the vault
                (address currency,) = abi.decode(params[i], (address, uint256));
                _requireListed(currency);
            } else {
                revert UnsupportedV4Action(action);
            }
        }
    }

    function _v4Single(PoolKey memory k, bool zeroForOne) internal view returns (address tin, address tout) {
        _requireHook(k.hooks);
        _requireListed(k.currency0);
        _requireListed(k.currency1);
        (tin, tout) = zeroForOne ? (k.currency0, k.currency1) : (k.currency1, k.currency0);
    }

    /// @dev Exact input: start -> path[0] -> ... -> path[last] (returns the output token).
    ///      Exact output: the router walks the path from the end back to path[0], which is the input token.
    function _v4Path(address start, PathKey[] memory path, bool exactIn) internal view returns (address other) {
        uint256 n = path.length;
        if (n == 0 || n > MAX_HOPS) revert BadPath();
        _requireListed(start);
        for (uint256 i = 0; i < n; i++) {
            _requireHook(path[i].hooks);
            _requireListed(path[i].intermediateCurrency);
        }
        other = exactIn ? path[n - 1].intermediateCurrency : path[0].intermediateCurrency;
    }

    function _requireHook(address h) internal view {
        if (h != address(0) && !isHookAllowed[h]) revert HookNotAllowed(h);
    }

    // ------------------------------------------------------------------ price and size

    function _checkAndRecord(Pending[] storage list, address vault, Swap memory s) internal {
        if (s.amount == 0 || s.limit == 0) revert BadAmount();
        if (s.tokenIn == s.tokenOut) revert BuysBackWhatItSold(s.tokenOut);
        uint256 n = list.length;
        for (uint256 i = 0; i < n; i++) {
            if (list[i].sold && list[i].token == s.tokenOut) revert BuysBackWhatItSold(s.tokenOut);
        }
        if (s.exactIn) {
            _requireMaxIn(s.tokenIn, s.amount);
            uint256 required = _minOut(s.tokenIn, s.tokenOut, s.amount);
            if (s.limit < required) revert PriceTooLow(s.limit, required);
        } else {
            _requireMaxIn(s.tokenIn, s.limit);
            uint256 allowed = _maxIn(s.tokenIn, s.tokenOut, s.amount);
            if (s.limit > allowed) revert PriceTooHigh(s.limit, allowed);
        }
        int256 maxIn = (s.exactIn ? s.amount : s.limit).toInt256();
        int256 minOut = (s.exactIn ? s.limit : s.amount).toInt256();
        _add(list, vault, s.tokenIn, -maxIn, -maxIn, true);
        _add(list, vault, s.tokenOut, minOut, minOut, false);
    }

    function _minOut(address tokenIn, address tokenOut, uint256 amountIn) internal view returns (uint256) {
        return Math.mulDiv(
            _fairOut(tokenIn, tokenOut, amountIn, Math.Rounding.Ceil), BPS - maxSlippageBps, BPS, Math.Rounding.Ceil
        );
    }

    function _maxIn(address tokenIn, address tokenOut, uint256 amountOut) internal view returns (uint256) {
        return Math.mulDiv(_fairOut(tokenOut, tokenIn, amountOut, Math.Rounding.Floor), BPS + maxSlippageBps, BPS);
    }

    function _requireMaxIn(address token, uint256 amount) internal view {
        uint256 max = _tokens[token].maxAmountIn;
        if (max == 0) revert TokenNotAllowed(token);
        if (amount > max) revert AmountTooLarge(token, amount, max);
    }

    function _requireListed(address token) internal view {
        if (_tokens[token].feed == address(0)) revert TokenNotAllowed(token);
    }

    // slither-disable-next-line timestamp
    function _checkDeadline(uint256 deadline) internal view {
        if (deadline < block.timestamp || deadline > block.timestamp + maxDeadline) revert BadDeadline(deadline);
    }

    /// @dev Value of `amountIn` of `tokenIn` in `tokenOut` at feed prices, rounded in the vault's favour.
    function _fairOut(address tokenIn, address tokenOut, uint256 amountIn, Math.Rounding r)
        internal
        view
        returns (uint256)
    {
        uint256 value = Math.mulDiv(amountIn, _price(tokenIn), 10 ** _tokens[tokenIn].tokenDecimals, r);
        return Math.mulDiv(value, 10 ** _tokens[tokenOut].tokenDecimals, _price(tokenOut), r);
    }

    // slither-disable-start timestamp,unused-return
    function _price(address token) internal view returns (uint256) {
        TokenConfig memory t = _tokens[token];
        if (t.feed == address(0)) revert TokenNotAllowed(token);
        (uint80 roundId, int256 answer,, uint256 updatedAt, uint80 answeredInRound) =
            IChainlinkFeed(t.feed).latestRoundData();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > t.maxAge) {
            revert StalePrice(token);
        }
        if (answeredInRound < roundId) revert StalePrice(token);
        if (answer <= 0) revert BadPrice(token);
        uint256 p = uint256(answer);
        // a feed that is clamped reports exactly its bound, so the bounds themselves are refused
        if (p <= t.minPrice || p >= t.maxPrice) revert BadPrice(token);
        return p * 10 ** (18 - t.feedDecimals);
    }
    // slither-disable-end timestamp,unused-return

    /// @dev The `to` of `transferFrom(from, to, amount)`.
    function _secondAddress(bytes calldata args) internal pure returns (address to) {
        (, to) = abi.decode(args, (address, address));
    }

    // ------------------------------------------------------------------ after-batch balance check

    function _key(address caller, address vault) internal pure returns (bytes32) {
        return keccak256(abi.encode(caller, vault));
    }

    function _balance(address token, address vault) internal view returns (uint256) {
        return token == NATIVE ? vault.balance : IERC20Like(token).balanceOf(vault);
    }

    /// @dev Exact worth of an amount at feed prices, in units all tokens share (no rounding).
    function _worth(address token, int256 amount) internal view returns (uint256) {
        return uint256(amount < 0 ? -amount : amount) * _price(token) * 10 ** (24 - _tokens[token].tokenDecimals);
    }

    function _add(Pending[] storage list, address vault, address token, int256 delta, int256 traded, bool sold)
        internal
    {
        uint256 n = list.length;
        for (uint256 i = 0; i < n; i++) {
            if (list[i].token == token) {
                list[i].minDelta += delta;
                list[i].traded += traded;
                if (sold) list[i].sold = true;
                return;
            }
        }
        list.push(Pending(token, _balance(token, vault), delta, traded, sold));
    }

    // slither-disable-next-line calls-loop
    function _afterBatch(address caller, address vault) internal {
        bytes32 key = _key(caller, vault);
        Pending[] storage list = _pending[key];
        uint256 n = list.length;
        (uint256 paid, uint256 got) = (0, 0);
        for (uint256 i = 0; i < n; i++) {
            Pending memory p = list[i];
            int256 actual = _balance(p.token, vault).toInt256() - p.before.toInt256();
            if (actual < p.minDelta) revert BalanceCheckFailed(p.token, actual, p.minDelta);
            if (p.traded < 0) paid += _worth(p.token, p.traded);
            else if (p.traded > 0) got += _worth(p.token, p.traded);
        }
        if (got * BPS < paid * (BPS - maxSlippageBps)) revert BatchLosesTooMuch(paid, got);
        delete _pending[key];
    }
}
