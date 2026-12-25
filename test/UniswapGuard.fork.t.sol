// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {EPKVault, IEPKVaultEmergency} from "epk/v2/EPKVault.sol";
import {EPKVaultFactory} from "epk/v2/EPKVaultFactory.sol";
import {EPKRegistry} from "epk/v2/EPKRegistry.sol";

import {UniswapGuard} from "../contracts/uniswap/UniswapGuard.sol";
import {V4PoolSeeder, PoolKeyLike} from "./helpers/V4PoolSeeder.sol";

interface IPermit2Like {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
    function allowance(address owner, address token, address spender)
        external
        view
        returns (uint160 amount, uint48 expiration, uint48 nonce);
}

contract JunkToken is ERC20 {
    constructor() ERC20("Junk", "JUNK") {
        _mint(msg.sender, 1e30);
    }
}

/// A real EPK vault (ibiti-epk-core 2.4.2, unchanged) on a fork of Base mainnet, trading through the
/// real Uniswap Universal Router 2.1.2, Permit2, v2 / v3 pools and the v4 PoolManager, priced by the
/// real Chainlink ETH/USD and USDC/USD feeds. Nothing is spent: everything happens inside the fork.
///
///   forge test --match-path test/UniswapGuard.fork.t.sol -vv
///   (BASE_RPC_URL / FORK_BLOCK override the archive RPC and the pinned block)
contract UniswapGuardForkTest is Test {
    // Base mainnet (chain 8453)
    address constant UR = 0xd6145b2D3F379919E8CdEda7B97e37c4b2Ca9c40; // UniversalRouterV2_1_2
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant ETH_USD = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address constant USDC_USD = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;

    bytes4 constant UR_EXECUTE = 0x3593564c; // execute(bytes,bytes[],uint256)
    bytes4 constant UR_EXECUTE_NO_DEADLINE = 0x24856bc3; // execute(bytes,bytes[])
    address constant MSG_SENDER = address(1);
    address constant ADDRESS_THIS = address(2);

    // Universal Router commands / v4 actions
    uint8 constant V3_IN = 0x00;
    uint8 constant V3_OUT = 0x01;
    uint8 constant SWEEP = 0x04;
    uint8 constant TRANSFER = 0x05;
    uint8 constant V2_IN = 0x08;
    uint8 constant V4 = 0x10;
    uint8 constant SUB_PLAN = 0x21;
    uint8 constant A_IN_SINGLE = 0x06;
    uint8 constant A_SETTLE_ALL = 0x0c;
    uint8 constant A_TAKE = 0x0e;
    uint8 constant A_TAKE_ALL = 0x0f;

    uint24 constant V4_FEE = 777; // our own test pool: a fee nobody else uses
    int24 constant V4_SPACING = 10;

    uint256 constant FORK_BLOCK = 65_700_600; // Base, 2026-12-03

    uint256 constant OP_PK = 0x0F;
    uint256 constant AGENT_PK = 0xA1;
    uint256 constant ENV = 1; // AI-agent sessions, guarded
    uint256 constant ENV_NOGUARD = 2;

    EPKVault vault;
    UniswapGuard guard;
    JunkToken junk;
    uint256 pid;

    address admin = makeAddr("admin");
    address manager = makeAddr("sessionManager");
    address friend = makeAddr("friend");
    address attacker = makeAddr("attacker");

    function setUp() public {
        // a fixed block keeps every run identical (and cached); the RPC must keep archive state
        vm.createSelectFork(
            vm.envOr("BASE_RPC_URL", string("https://8453.rpc.thirdweb.com")), vm.envOr("FORK_BLOCK", FORK_BLOCK)
        );
        junk = new JunkToken();
        _deployGuard(new address[](0));
        _deployVault();
        deal(USDC, address(vault), 50_000e6);
        deal(WETH, address(vault), 20e18);
    }

    // ------------------------------------------------------------------ setup

    function _deployGuard(address[] memory hooks) internal {
        address[] memory routers = new address[](1);
        routers[0] = UR;
        UniswapGuard.TokenInit[] memory t = new UniswapGuard.TokenInit[](2);
        // token  feed  max age  max per trade  price sanity bounds (8 decimals)
        t[0] = UniswapGuard.TokenInit(WETH, ETH_USD, 1 hours, 10e18, 100e8, 100_000e8);
        t[1] = UniswapGuard.TokenInit(USDC, USDC_USD, 25 hours, 20_000e6, 0.9e8, 1.1e8);
        guard = new UniswapGuard(
            UniswapGuard.Config({
                routers: routers,
                permit2: PERMIT2,
                poolManager: POOL_MANAGER,
                wrappedNative: WETH,
                maxSlippageBps: 100, // 1 %
                maxDeadline: 10 minutes,
                hooks: hooks,
                tokens: t
            })
        );
    }

    function _deployVault() internal {
        EPKVault impl = new EPKVault();
        EPKRegistry registry = new EPKRegistry(makeAddr("registryOwner"), address(impl), address(0));
        EPKVaultFactory factory = new EPKVaultFactory(address(impl), address(registry));
        address[] memory g = new address[](2);
        g[0] = makeAddr("guardian");
        g[1] = makeAddr("guardian2");
        vm.prank(admin);
        vault = EPKVault(payable(factory.createVault(g, 1 days, address(0), bytes32("uniswap"))));

        vm.startPrank(admin);
        vault.setAsset(USDC, 1_000_000e6, 1 days, type(uint128).max);
        vault.setAsset(WETH, 500e18, 1 days, type(uint128).max);
        IEPKVaultEmergency(address(vault)).setSpender(PERMIT2, true); // token approvals go to Permit2 only; a spender never receives a transfer
        vault.addDestination(friend);

        pid = vault.createPolicy(vm.addr(OP_PK), 0, 0, address(guard));
        vault.setAgent(pid, vm.addr(OP_PK), true, 0);
        vault.setSessionManager(manager);
        vault.setEnvelope(ENV, true, 1 days, 0);
        vault.setEnvelope(ENV_NOGUARD, true, 1 days, 0);

        (address[] memory targets, bytes4[] memory sels) = _tradingCalls();
        for (uint256 i = 0; i < targets.length; i++) {
            vault.setCall(pid, targets[i], sels[i], true);
            vault.setEnvelopeCall(ENV, targets[i], sels[i], true);
            vault.setEnvelopeCall(ENV_NOGUARD, targets[i], sels[i], true);
        }
        vault.setEnvelopeBudgetCap(ENV, USDC, 10_000e6);
        vault.setEnvelopeBudgetCap(ENV, WETH, 5e18);
        vault.setEnvelopeBudgetCap(ENV_NOGUARD, USDC, 10_000e6);
        vault.setEnvelopeGuard(ENV, address(guard));
        vault.finalizeSetup();
        vm.stopPrank();
    }

    /// Calls the vault lets a trading policy make; the guard decides what is acceptable inside them.
    function _tradingCalls() internal view returns (address[] memory targets, bytes4[] memory sels) {
        targets = new address[](8);
        sels = new bytes4[](8);
        (targets[0], sels[0]) = (USDC, IERC20.approve.selector);
        (targets[1], sels[1]) = (WETH, IERC20.approve.selector);
        (targets[2], sels[2]) = (address(junk), IERC20.approve.selector);
        (targets[3], sels[3]) = (PERMIT2, IPermit2Like.approve.selector);
        (targets[4], sels[4]) = (UR, UR_EXECUTE);
        (targets[5], sels[5]) = (UR, UR_EXECUTE_NO_DEADLINE);
        (targets[6], sels[6]) = (WETH, IERC20.transfer.selector);
        (targets[7], sels[7]) = (USDC, IERC20.transfer.selector);
    }

    // ------------------------------------------------------------------ batch builders

    function _now() internal view returns (uint256) {
        return vm.getBlockTimestamp();
    }

    /// approve(Permit2) -> Permit2.approve(router) -> router call -> both allowances back to zero
    function _batch(address tokenIn, uint256 amountIn, bytes memory routerCall)
        internal
        view
        returns (EPKVault.Call[] memory c)
    {
        c = new EPKVault.Call[](5);
        c[0] = EPKVault.Call(tokenIn, 0, abi.encodeCall(IERC20.approve, (PERMIT2, amountIn)));
        c[1] = EPKVault.Call(
            PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (tokenIn, UR, uint160(amountIn), uint48(_now() + 5 minutes)))
        );
        c[2] = EPKVault.Call(UR, 0, routerCall);
        c[3] = EPKVault.Call(PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (tokenIn, UR, 0, 0)));
        c[4] = EPKVault.Call(tokenIn, 0, abi.encodeCall(IERC20.approve, (PERMIT2, 0)));
    }

    function _exec1(uint8 command, bytes memory input) internal view returns (bytes memory) {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = input;
        return abi.encodeWithSelector(UR_EXECUTE, abi.encodePacked(command), inputs, _now() + 5 minutes);
    }

    function _v3In(address recipient, uint256 amountIn, uint256 minOut, bytes memory path, bool payerIsUser)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encode(recipient, amountIn, minOut, path, payerIsUser, new uint256[](0));
    }

    function _v2In(address recipient, uint256 amountIn, uint256 minOut, address a, address b)
        internal
        pure
        returns (bytes memory)
    {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (a, b);
        return abi.encode(recipient, amountIn, minOut, path, true, new uint256[](0));
    }

    function _usdcToWethV3(address recipient, uint256 amountIn, uint256 minOut) internal view returns (bytes memory) {
        return _exec1(V3_IN, _v3In(recipient, amountIn, minOut, abi.encodePacked(USDC, uint24(500), WETH), true));
    }

    function _sign(uint256 policyId, uint256 pk, EPKVault.Call[] memory calls)
        internal
        view
        returns (uint256 deadline, bytes memory sig)
    {
        deadline = _now() + 1 hours;
        bytes32 d = vault.getExecuteDigest(policyId, vm.addr(pk), calls, vault.nonces(policyId), deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, d);
        sig = abi.encodePacked(r, s, v);
    }

    function _exec(uint256 policyId, uint256 pk, EPKVault.Call[] memory calls) internal {
        (uint256 deadline, bytes memory sig) = _sign(policyId, pk, calls);
        vm.prank(vm.addr(pk));
        vault.execute(policyId, calls, deadline, sig, "");
    }

    function _execFails(EPKVault.Call[] memory calls, bytes4 selector) internal {
        (uint256 deadline, bytes memory sig) = _sign(pid, OP_PK, calls);
        vm.expectPartialRevert(selector);
        vm.prank(vm.addr(OP_PK));
        vault.execute(pid, calls, deadline, sig, "");
    }

    function _openSession(uint256 envelopeId) internal returns (uint256 sid) {
        address agent = vm.addr(AGENT_PK);
        vm.prank(manager);
        sid = vault.openSession(envelopeId, agent, agent, uint48(_now() + 1 hours));
    }

    // ------------------------------------------------------------------ v4: our own pool on the real PoolManager

    function _v4Key(address hooks) internal pure returns (PoolKeyLike memory) {
        // currency0 < currency1: WETH (0x42..) < USDC (0x83..)
        return PoolKeyLike(WETH, USDC, V4_FEE, V4_SPACING, hooks);
    }

    /// Full-range WETH/USDC pool at the Chainlink price.
    function _seedV4Pool() internal {
        V4PoolSeeder seeder = new V4PoolSeeder(POOL_MANAGER);
        deal(WETH, address(seeder), 600e18);
        deal(USDC, address(seeder), 1_000_000e6);
        uint256 ethUsd = guard.price(WETH);
        uint256 usdcUsd = guard.price(USDC);
        // raw USDC units per raw WETH unit, as a Q192 number
        uint256 priceX192 = Math.mulDiv(ethUsd * 1e6, 2 ** 192, usdcUsd * 1e18);
        uint160 sqrtPriceX96 = uint160(Math.sqrt(priceX192));
        seeder.seed(_v4Key(address(0)), sqrtPriceX96, -887_270, 887_270, 2e16); // about 500 WETH + 800,000 USDC
    }

    function _v4SwapIn(PoolKeyLike memory key, uint128 amountIn, uint128 minOut, uint8 lastAction, address takeTo)
        internal
        view
        returns (bytes memory)
    {
        bytes memory actions = abi.encodePacked(A_IN_SINGLE, A_SETTLE_ALL, lastAction);
        bytes[] memory params = new bytes[](3);
        // ExactInputSingleParams(poolKey, zeroForOne, amountIn, amountOutMinimum, minHopPriceX36, hookData)
        params[0] = abi.encode(UniswapGuard.V4ExactInSingle(_guardKey(key), false, amountIn, minOut, 0, ""));
        params[1] = abi.encode(USDC, uint256(amountIn));
        params[2] = lastAction == A_TAKE
            ? abi.encode(WETH, takeTo, uint256(0)) // TAKE(currency, recipient, amount): 0 = everything
            : abi.encode(WETH, uint256(minOut));
        return _exec1(V4, abi.encode(actions, params));
    }

    function _guardKey(PoolKeyLike memory k) internal pure returns (UniswapGuard.PoolKey memory) {
        return UniswapGuard.PoolKey(k.currency0, k.currency1, k.fee, k.tickSpacing, k.hooks);
    }

    // ================================================================== allowed trades

    function test_v3_exactIn_swap() public {
        uint256 amountIn = 1_000e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        uint256 wethBefore = IERC20(WETH).balanceOf(address(vault));

        _exec(pid, OP_PK, _batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut)));

        uint256 got = IERC20(WETH).balanceOf(address(vault)) - wethBefore;
        assertGe(got, minOut, "at least the fair price minus 1 %");
        assertEq(IERC20(USDC).allowance(address(vault), PERMIT2), 0, "no allowance survives");
        (uint160 left,,) = IPermit2Like(PERMIT2).allowance(address(vault), USDC, UR);
        assertEq(left, 0, "no Permit2 allowance survives");
        emit log_named_decimal_uint("v3: WETH received for 1,000 USDC", got, 18);
        emit log_named_decimal_uint("v3: guaranteed minimum", minOut, 18);
    }

    function test_v3_exactOut_swap() public {
        uint256 amountOut = 0.1e18;
        uint256 maxIn = guard.maximumIn(USDC, WETH, amountOut);
        uint256 usdcBefore = IERC20(USDC).balanceOf(address(vault));
        bytes memory path = abi.encodePacked(WETH, uint24(500), USDC); // exact output: reversed
        bytes memory call_ =
            _exec1(V3_OUT, abi.encode(MSG_SENDER, amountOut, maxIn, path, true, new uint256[](0)));

        _exec(pid, OP_PK, _batch(USDC, maxIn, call_));

        assertLe(usdcBefore - IERC20(USDC).balanceOf(address(vault)), maxIn);
    }

    function test_v2_exactIn_swap() public {
        uint256 amountIn = 100e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        uint256 wethBefore = IERC20(WETH).balanceOf(address(vault));

        _exec(pid, OP_PK, _batch(USDC, amountIn, _exec1(V2_IN, _v2In(MSG_SENDER, amountIn, minOut, USDC, WETH))));

        assertGe(IERC20(WETH).balanceOf(address(vault)) - wethBefore, minOut);
    }

    function test_v4_exactIn_swap() public {
        _seedV4Pool();
        uint128 amountIn = 1_000e6;
        uint128 minOut = uint128(guard.minimumOut(USDC, WETH, amountIn));
        uint256 wethBefore = IERC20(WETH).balanceOf(address(vault));

        _exec(pid, OP_PK, _batch(USDC, amountIn, _v4SwapIn(_v4Key(address(0)), amountIn, minOut, A_TAKE_ALL, address(0))));

        uint256 got = IERC20(WETH).balanceOf(address(vault)) - wethBefore;
        assertGe(got, minOut);
        emit log_named_decimal_uint("v4: WETH received for 1,000 USDC", got, 18);
    }

    /// An AI agent with a short-lived session key trades inside the envelope the owner set.
    function test_aiAgentSession_swap() public {
        uint256 sid = _openSession(ENV);
        uint256 amountIn = 500e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        _exec(sid, AGENT_PK, _batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut)));
    }

    // ================================================================== attacks (all refused)

    // 1. swap the vault's tokens and send the output to the attacker
    function test_attack_outputToAttacker() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        _execFails(_batch(USDC, 1_000e6, _usdcToWethV3(attacker, 1_000e6, minOut)), UniswapGuard.RecipientNotVault.selector);
    }

    // 2. sell at any price (minimum out = 1): sandwich bait
    function test_attack_noSlippageProtection() public {
        _execFails(_batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, 1)), UniswapGuard.PriceTooLow.selector);
    }

    // 3. overpay on an exact-output swap
    function test_attack_overpayExactOutput() public {
        uint256 maxIn = guard.maximumIn(USDC, WETH, 0.1e18) * 2;
        bytes memory path = abi.encodePacked(WETH, uint24(500), USDC);
        bytes memory c = _exec1(V3_OUT, abi.encode(MSG_SENDER, uint256(0.1e18), maxIn, path, true, new uint256[](0)));
        _execFails(_batch(USDC, maxIn, c), UniswapGuard.PriceTooHigh.selector);
    }

    // 4. route through a worthless token
    function test_attack_junkTokenInPath() public {
        bytes memory path = abi.encodePacked(USDC, uint24(500), address(junk), uint24(500), WETH);
        bytes memory c = _exec1(V3_IN, _v3In(MSG_SENDER, 1_000e6, 1e18, path, true));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.TokenNotAllowed.selector);
    }

    // 5. a v4 pool with an unknown hook (hooks can take a cut of every swap)
    function test_attack_v4UnknownHook() public {
        address evilHook = makeAddr("evilHook");
        uint128 minOut = uint128(guard.minimumOut(USDC, WETH, 1_000e6));
        bytes memory c = _v4SwapIn(_v4Key(evilHook), 1_000e6, minOut, A_TAKE_ALL, address(0));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.HookNotAllowed.selector);
    }

    // 6. v4: take the swap output to the attacker instead of TAKE_ALL to the vault
    function test_attack_v4TakeToAttacker() public {
        uint128 minOut = uint128(guard.minimumOut(USDC, WETH, 1_000e6));
        bytes memory c = _v4SwapIn(_v4Key(address(0)), 1_000e6, minOut, A_TAKE, attacker);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedV4Action.selector);
    }

    // 7. swap into the router, then SWEEP / TRANSFER it out
    function test_attack_sweepFromRouter() public {
        bytes memory c = _exec1(SWEEP, abi.encode(WETH, attacker, uint256(0)));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCommand.selector);
        c = _exec1(TRANSFER, abi.encode(WETH, attacker, uint256(1)));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCommand.selector);
    }

    // 8. hide commands in a sub-plan
    function test_attack_subPlan() public {
        bytes[] memory inner = new bytes[](1);
        inner[0] = abi.encode(WETH, attacker, uint256(0));
        bytes memory c = _exec1(SUB_PLAN, abi.encode(abi.encodePacked(SWEEP), inner));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCommand.selector);
    }

    // 9. a swap marked "may fail" (it would then pull tokens without a result being guaranteed)
    function test_attack_allowRevertFlag() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _v3In(MSG_SENDER, 1_000e6, minOut, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory c = abi.encodeWithSelector(UR_EXECUTE, abi.encodePacked(V3_IN | 0x80), inputs, _now() + 5 minutes);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.AllowRevertNotAllowed.selector);
    }

    // 10. spend whatever the router holds instead of the vault's own tokens
    function test_attack_payerNotVault() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        bytes memory c = _exec1(V3_IN, _v3In(MSG_SENDER, 1_000e6, minOut, abi.encodePacked(USDC, uint24(500), WETH), false));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.PayerNotVault.selector);
    }

    // 11. give the Permit2 allowance to the attacker
    function test_attack_permit2ToAttacker() public {
        EPKVault.Call[] memory c = _batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, 1));
        c[1] = EPKVault.Call(
            PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (USDC, attacker, uint160(1_000e6), uint48(_now() + 5 minutes)))
        );
        _execFails(c, UniswapGuard.Permit2ToNonRouter.selector);
    }

    // 12. a Permit2 allowance that lasts a year (pulled later)
    function test_attack_longPermit2Allowance() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        EPKVault.Call[] memory c = _batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, minOut));
        c[1] = EPKVault.Call(
            PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (USDC, UR, uint160(1_000e6), uint48(_now() + 365 days)))
        );
        _execFails(c, UniswapGuard.BadDeadline.selector);
    }

    // 13. sign now, run much later
    function test_attack_farDeadline() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _v3In(MSG_SENDER, 1_000e6, minOut, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory c = abi.encodeWithSelector(UR_EXECUTE, abi.encodePacked(V3_IN), inputs, _now() + 30 days);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.BadDeadline.selector);
        c = abi.encodeWithSelector(UR_EXECUTE_NO_DEADLINE, abi.encodePacked(V3_IN), inputs);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCall.selector);
    }

    // 14. one oversized trade
    function test_attack_tooLargeTrade() public {
        uint256 amountIn = 30_000e6; // cap is 20,000 USDC per swap
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        _execFails(_batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut)), UniswapGuard.AmountTooLarge.selector);
    }

    // 15. trade on a stale price
    function test_attack_stalePrice() public {
        vm.warp(_now() + 2 days);
        _execFails(_batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, 1e18)), UniswapGuard.StalePrice.selector);
    }

    // 16. swap, then move the output out in the same batch: the after-batch check sees the real result
    function test_attack_moveOutputAfterSwap() public {
        uint256 amountIn = 1_000e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        EPKVault.Call[] memory b = _batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut));
        EPKVault.Call[] memory c = new EPKVault.Call[](6);
        for (uint256 i = 0; i < 5; i++) {
            c[i] = b[i];
        }
        c[5] = EPKVault.Call(WETH, 0, abi.encodeCall(IERC20.transfer, (friend, minOut)));
        _execFails(c, UniswapGuard.BalanceCheckFailed.selector);
    }

    // 17. an AI agent session WITHOUT a guard cannot reach the router at all (vault rule)
    function test_attack_sessionWithoutGuard() public {
        uint256 sid = _openSession(ENV_NOGUARD);
        uint256 minOut = guard.minimumOut(USDC, WETH, 500e6);
        EPKVault.Call[] memory c = _batch(USDC, 500e6, _usdcToWethV3(MSG_SENDER, 500e6, minOut));
        (uint256 deadline, bytes memory sig) = _sign(sid, AGENT_PK, c);
        vm.expectRevert(EPKVault.GuardRequired.selector);
        vm.prank(vm.addr(AGENT_PK));
        vault.execute(sid, c, deadline, sig, "");
    }

    // ------------------------------------------------------------------ there and back in one batch
    //
    // The vault charges the net outflow of a batch, so a trade there and back costs the daily limit only its loss.
    // Before rule set 2 a stolen key could do this on the same fork: ten batches turned over 150,000 USDC and the
    // limit was charged 1,588. In a pool of the thief's own, up to 1 % of every leg would have gone to the thief.

    /// Allowances for both tokens around any router calls (all allowances are back at zero in the end).
    function _bothWays(uint256 usdc, uint256 weth, bytes memory first, bytes memory second)
        internal
        view
        returns (EPKVault.Call[] memory c)
    {
        uint48 until = uint48(_now() + 5 minutes);
        c = new EPKVault.Call[](second.length == 0 ? 9 : 10);
        c[0] = EPKVault.Call(USDC, 0, abi.encodeCall(IERC20.approve, (PERMIT2, usdc)));
        c[1] = EPKVault.Call(PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (USDC, UR, uint160(usdc), until)));
        c[2] = EPKVault.Call(WETH, 0, abi.encodeCall(IERC20.approve, (PERMIT2, weth)));
        c[3] = EPKVault.Call(PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (WETH, UR, uint160(weth), until)));
        c[4] = EPKVault.Call(PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (USDC, UR, 0, 0)));
        c[5] = EPKVault.Call(USDC, 0, abi.encodeCall(IERC20.approve, (PERMIT2, 0)));
        c[6] = EPKVault.Call(PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (WETH, UR, 0, 0)));
        c[7] = EPKVault.Call(WETH, 0, abi.encodeCall(IERC20.approve, (PERMIT2, 0)));
        // the trades go between granting and taking back
        uint256 k = second.length == 0 ? 1 : 2;
        for (uint256 i = 7 + k; i >= 4 + k; i--) {
            c[i] = c[i - k];
        }
        c[4] = EPKVault.Call(UR, 0, first);
        if (k == 2) c[5] = EPKVault.Call(UR, 0, second);
    }

    function _two(uint8 commandA, bytes memory a, uint8 commandB, bytes memory b) internal view returns (bytes memory) {
        bytes[] memory inputs = new bytes[](2);
        (inputs[0], inputs[1]) = (a, b);
        return abi.encodeWithSelector(UR_EXECUTE, abi.encodePacked(commandA, commandB), inputs, _now() + 5 minutes);
    }

    function _buysBack(EPKVault.Call[] memory c, address token) internal {
        (uint256 deadline, bytes memory sig) = _sign(pid, OP_PK, c);
        vm.expectRevert(abi.encodeWithSelector(UniswapGuard.BuysBackWhatItSold.selector, token));
        vm.prank(vm.addr(OP_PK));
        vault.execute(pid, c, deadline, sig, "");
    }

    // 18. trade there and back in one batch, so that the daily limit sees only the loss
    function test_attack_buysBackWhatItSold() public {
        uint256 usdc = 15_000e6;
        uint256 weth = guard.minimumOut(USDC, WETH, usdc);
        uint256 back = guard.minimumOut(WETH, USDC, weth);
        bytes memory there = _v3In(MSG_SENDER, usdc, weth, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory return_ = _v3In(MSG_SENDER, weth, back, abi.encodePacked(WETH, uint24(500), USDC), true);

        // in one router call, in two router calls, and back through another Uniswap version
        _buysBack(_bothWays(usdc, weth, _two(V3_IN, there, V3_IN, return_), ""), USDC);
        _buysBack(_bothWays(usdc, weth, _exec1(V3_IN, there), _exec1(V3_IN, return_)), USDC);
        _buysBack(_bothWays(usdc, weth, _two(V3_IN, there, V2_IN, _v2In(MSG_SENDER, weth, back, WETH, USDC)), ""), USDC);
        // starting from the other token
        _buysBack(_bothWays(usdc, weth, _two(V3_IN, return_, V3_IN, there), ""), WETH);
        // and as a loop inside one path
        bytes memory loop = abi.encodePacked(USDC, uint24(500), WETH, uint24(500), USDC);
        _buysBack(_batch(USDC, usdc, _exec1(V3_IN, _v3In(MSG_SENDER, usdc, usdc, loop, true))), USDC);
    }

    // 19. the same inside a single V4_SWAP, where only the difference would ever be paid
    function test_attack_v4BuysBackWhatItSold() public {
        uint128 usdc = 15_000e6;
        uint128 weth = uint128(guard.minimumOut(USDC, WETH, usdc));
        uint128 back = uint128(guard.minimumOut(WETH, USDC, weth));
        UniswapGuard.PoolKey memory key = _guardKey(_v4Key(address(0)));
        bytes[] memory params = new bytes[](4);
        params[0] = abi.encode(UniswapGuard.V4ExactInSingle(key, false, usdc, weth, 0, ""));
        params[1] = abi.encode(UniswapGuard.V4ExactInSingle(key, true, weth, back, 0, ""));
        params[2] = abi.encode(USDC, uint256(usdc));
        params[3] = abi.encode(WETH, uint256(0));
        bytes memory actions = abi.encodePacked(A_IN_SINGLE, A_IN_SINGLE, A_SETTLE_ALL, A_TAKE_ALL);
        _buysBack(_batch(USDC, usdc, _exec1(V4, abi.encode(actions, params))), USDC);
    }

    /// One way, a trade is charged to the daily limit in full, and splitting it over two pools still works.
    function test_splitRoute_isChargedInFull() public {
        uint256 part = 5_000e6;
        uint256 min = guard.minimumOut(USDC, WETH, part);
        bytes memory v3 = _v3In(MSG_SENDER, part, min, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory v3b = _v3In(MSG_SENDER, part, min, abi.encodePacked(USDC, uint24(3000), WETH), true);
        uint256 left = vault.availableToSpend(USDC);
        _exec(pid, OP_PK, _batch(USDC, 2 * part, _two(V3_IN, v3, V3_IN, v3b)));
        assertEq(left - vault.availableToSpend(USDC), 2 * part, "charged in full");
    }

    /// A price feed that is clamped reports exactly its bound: that is no price.
    function test_attack_priceAtItsBound() public {
        int256[3] memory answers = [int256(100e8), int256(100_000e8), int256(99e8)];
        for (uint256 i = 0; i < answers.length; i++) {
            vm.mockCall(
                ETH_USD,
                abi.encodeWithSignature("latestRoundData()"),
                abi.encode(uint80(1), answers[i], _now(), _now(), uint80(1))
            );
            vm.expectRevert(abi.encodeWithSelector(UniswapGuard.BadPrice.selector, WETH));
            guard.price(WETH);
        }
        vm.clearMockedCalls();
        assertGt(guard.price(WETH), 0);
    }

    /// Since EPK 2.4.2 Permit2 is a spender, not a payee: the vault itself refuses to send tokens to it.
    function test_permit2IsNoPayee() public view {
        assertTrue(IEPKVaultEmergency(address(vault)).isSpender(PERMIT2));
        assertFalse(vault.isDestination(PERMIT2));
        assertEq(vault.vaultVersion(), 20_402);
        assertEq(guard.RULES(), 2);
    }
}
