// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {EPKVault, IEPKVaultEmergency} from "epk/v2/EPKVault.sol";
import {EPKVaultFactory} from "epk/v2/EPKVaultFactory.sol";
import {EPKRegistry} from "epk/v2/EPKRegistry.sol";

import {UniswapGuard} from "../../contracts/uniswap/UniswapGuard.sol";
import {V4PoolSeeder, PoolKeyLike} from "./V4PoolSeeder.sol";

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
///   forge test --match-path "test/**/*.fork.t.sol" -vv
///   (BASE_RPC_URL / FORK_BLOCK override the archive RPC and the pinned block)
abstract contract UniswapForkBase is Test {
    // Base mainnet (chain 8453)
    address constant UR = 0xd6145b2D3F379919E8CdEda7B97e37c4b2Ca9c40; // UniversalRouterV2_1_2
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant ETH_USD = 0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70;
    address constant USDC_USD = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;
    address constant CBBTC = 0xcbB7C0000aB88B473b1f5aFd9ef808440eed33Bf;
    address constant CBBTC_USD = 0x07DA0E54543a844a80ABE69c8A12F22B3aA59f9D;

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
    uint8 constant V2_OUT = 0x09;
    uint8 constant V4 = 0x10;
    uint8 constant SUB_PLAN = 0x21;
    uint8 constant A_IN_SINGLE = 0x06;
    uint8 constant A_IN = 0x07;
    uint8 constant A_OUT_SINGLE = 0x08;
    uint8 constant A_OUT = 0x09;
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

    function setUp() public virtual {
        // a fixed block keeps every run identical (and cached); the RPC must keep archive state
        vm.createSelectFork(
            vm.envOr("BASE_RPC_URL", string("https://8453.rpc.thirdweb.com")), vm.envOr("FORK_BLOCK", FORK_BLOCK)
        );
        junk = new JunkToken();
        _deployGuard(new address[](0));
        _deployVault(address(guard));
        deal(USDC, address(vault), 50_000e6);
        deal(WETH, address(vault), 20e18);
        vm.deal(address(vault), 10 ether);
    }

    // ------------------------------------------------------------------ setup

    function _deployGuard(address[] memory hooks) internal {
        address[] memory routers = new address[](1);
        routers[0] = UR;
        UniswapGuard.TokenInit[] memory t = new UniswapGuard.TokenInit[](3);
        // token  feed  max age  max per trade  price sanity bounds (8 decimals)
        t[0] = UniswapGuard.TokenInit(WETH, ETH_USD, 1 hours, 10e18, 100e8, 100_000e8);
        t[1] = UniswapGuard.TokenInit(USDC, USDC_USD, 25 hours, 20_000e6, 0.9e8, 1.1e8);
        t[2] = UniswapGuard.TokenInit(CBBTC, CBBTC_USD, 25 hours, 1e8, 1_000e8, 1_000_000e8);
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

    /// `validator` is what the trading policy and the guarded envelope ask: the guard, or a composite with it.
    function _deployVault(address validator) internal {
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
        vault.setAsset(CBBTC, 10e8, 1 days, type(uint128).max);
        vault.setAsset(address(0), 100 ether, 1 days, type(uint128).max);
        IEPKVaultEmergency(address(vault)).setSpender(PERMIT2, true); // token approvals go to Permit2 only; a spender never receives a transfer
        IEPKVaultEmergency(address(vault)).setSpender(WETH, true); // wrapping, a call with native coin
        vault.addDestination(friend);

        pid = vault.createPolicy(vm.addr(OP_PK), 0, 10 ether, validator);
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
        vault.setEnvelopeGuard(ENV, validator);
        vault.finalizeSetup();
        vm.stopPrank();
    }

    /// Calls the vault lets a trading policy make; the guard decides what is acceptable inside them.
    function _tradingCalls() internal view virtual returns (address[] memory targets, bytes4[] memory sels) {
        targets = new address[](11);
        sels = new bytes4[](11);
        (targets[0], sels[0]) = (USDC, IERC20.approve.selector);
        (targets[1], sels[1]) = (WETH, IERC20.approve.selector);
        (targets[2], sels[2]) = (address(junk), IERC20.approve.selector);
        (targets[3], sels[3]) = (PERMIT2, IPermit2Like.approve.selector);
        (targets[4], sels[4]) = (UR, UR_EXECUTE);
        (targets[5], sels[5]) = (UR, UR_EXECUTE_NO_DEADLINE);
        (targets[6], sels[6]) = (WETH, IERC20.transfer.selector);
        (targets[7], sels[7]) = (USDC, IERC20.transfer.selector);
        (targets[8], sels[8]) = (CBBTC, IERC20.approve.selector);
        (targets[9], sels[9]) = (WETH, bytes4(0xd0e30db0)); // deposit()
        (targets[10], sels[10]) = (friend, bytes4(0)); // plain payments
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

    // ------------------------------------------------------------------ batches with several trades

    /// Allowances for USDC and WETH around one or two router calls (all back at zero in the end).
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

    /// One v4 swap action, paid with USDC, the result taken to the vault.
    function _v4Call(uint8 action, bytes memory swap, uint256 maxIn) internal view returns (bytes memory) {
        bytes[] memory params = new bytes[](3);
        params[0] = swap;
        params[1] = abi.encode(USDC, maxIn);
        params[2] = abi.encode(WETH, uint256(0));
        return _exec1(V4, abi.encode(abi.encodePacked(action, A_SETTLE_ALL, A_TAKE_ALL), params));
    }
}
