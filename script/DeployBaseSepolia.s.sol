// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {EPKVault, IEPKVaultEmergency} from "epk/v2/EPKVault.sol";
import {EPKVaultFactory} from "epk/v2/EPKVaultFactory.sol";
import {EPKRegistry} from "epk/v2/EPKRegistry.sol";

import {UniswapGuard} from "../contracts/uniswap/UniswapGuard.sol";
import {DemoCheck} from "./DemoCheck.sol";
import {V4RangeSeeder} from "./V4RangeSeeder.sol";
import {PoolKeyLike} from "../test/helpers/V4PoolSeeder.sol";

/// Test dollar for the demo (6 decimals like USDC); the guard prices it with Chainlink USDC/USD.
contract DemoUSD is ERC20 {
    constructor(address to) ERC20("EPK Demo USD", "dUSD") {
        _mint(to, 1_000_000e6);
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }
}

interface IWETH {
    function deposit() external payable;
}

/// Live demo on Base Sepolia: a real EPK vault (ibiti-epk-core 2.4.2, unchanged) guarded by UniswapGuard,
/// trading on the real Uniswap Universal Router 2.1.2 / Permit2 / v4 PoolManager, priced by real Chainlink.
/// The founder's wallet (DEMO_OWNER) is the policy signer and the agent: he signs and sends every batch.
///
///   DEPLOYER_PK=... DEMO_OWNER=0x... DEMO_GUARDIAN1=0x... DEMO_GUARDIAN2=0x... DEMO_RECOVERY=0x... \
///   forge script script/DeployBaseSepolia.s.sol --rpc-url https://sepolia.base.org --broadcast
///   forge script script/DeployBaseSepolia.s.sol --rpc-url https://sepolia.base.org --sig "record()"
///
/// The first command only leaves a note; `record()` looks at what is really on chain and then writes the record. A
/// rehearsal (without --broadcast) writes nothing.
///
/// With DUSD=0x... only a new guard and a new vault are made; the demo dollar and its pool stay. (A guard is
/// immutable: new rules are a new guard, and a demo vault moves to them by being made again.)
contract DeployBaseSepolia is Script {
    string constant RECORD = "./deployments/base-sepolia.json";
    string constant NOTE = "./deployments/base-sepolia.next.json";

    // Base Sepolia (chain 84532)
    address constant UR = 0x8702463e73f74d0b6765aBceb314Ef07aCb92650; // UniversalRouterV2_1_2
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    address constant POOL_MANAGER = 0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    address constant ETH_USD = 0x4aDC67696bA383F43DD60A9e78F2C97Fbbfc7cb1;
    address constant USDC_USD = 0xd30e2101a97dcbAeBCBC04F14C3f624E67A35165;

    bytes4 constant UR_EXECUTE = 0x3593564c;
    bytes4 constant PERMIT2_APPROVE = 0x87517c45;
    uint24 constant FEE = 500; // 0.05 %
    int24 constant SPACING = 10;
    int24 constant HALF_WIDTH = 1_000; // liquidity within about ±10 % of the Chainlink price

    function run() external {
        require(block.chainid == 84532, "this is not Base Sepolia");
        uint256 pk = vm.envUint("DEPLOYER_PK");
        address me = vm.addr(pk);
        address owner = vm.envAddress("DEMO_OWNER");
        uint256 poolEth = vm.envOr("POOL_ETH", uint256(0.025 ether));
        address existing = vm.envOr("DUSD", address(0));
        if (existing != address(0)) return _again(pk, me, owner, existing);

        vm.startBroadcast(pk);
        DemoUSD dusd = new DemoUSD(me);
        UniswapGuard guard = _guard(address(dusd));
        Out memory o;
        (EPKVault vault, uint256 pid) = _vault(me, owner, address(guard), address(dusd));
        (o.key, o.tl, o.tu, o.liq) = _pool(guard, address(dusd), poolEth, me);
        IERC20(address(dusd)).transfer(address(vault), 1_000e6);
        uint256 ownerGas = vm.envOr("OWNER_GAS", uint256(0.003 ether));
        if (ownerGas != 0 && owner != me) payable(owner).transfer(ownerGas);
        vm.stopBroadcast();
        (o.dusd, o.guard, o.vault, o.pid, o.owner) = (address(dusd), address(guard), address(vault), pid, owner);
        _write(o);
    }

    /// A new guard and a new vault for the demo dollar and pool that exist already.
    function _again(uint256 pk, address me, address owner, address dusd) internal {
        string memory old = vm.readFile(RECORD);
        require(vm.parseJsonAddress(old, ".dusd") == dusd, "another demo dollar");
        vm.startBroadcast(pk);
        UniswapGuard guard = _guard(dusd);
        (EPKVault vault, uint256 pid) = _vault(me, owner, address(guard), dusd);
        IERC20(dusd).transfer(address(vault), 1_000e6);
        vm.stopBroadcast();
        Out memory o;
        o.key = PoolKeyLike(
            vm.parseJsonAddress(old, ".poolCurrency0"), vm.parseJsonAddress(old, ".poolCurrency1"), FEE, SPACING, address(0)
        );
        o.tl = int24(vm.parseJsonInt(old, ".tickLower"));
        o.tu = int24(vm.parseJsonInt(old, ".tickUpper"));
        o.liq = uint128(vm.parseJsonUint(old, ".liquidity"));
        (o.dusd, o.guard, o.vault, o.pid, o.owner) = (dusd, address(guard), address(vault), pid, owner);
        _write(o);
    }

    struct Out {
        PoolKeyLike key;
        int24 tl;
        int24 tu;
        uint128 liq;
        address dusd;
        address guard;
        address vault;
        uint256 pid;
        address owner;
    }

    function _write(Out memory o) internal {
        string memory j = "deploy";
        vm.serializeUint(j, "chainId", block.chainid);
        vm.serializeAddress(j, "universalRouter", UR);
        vm.serializeAddress(j, "permit2", PERMIT2);
        vm.serializeAddress(j, "poolManager", POOL_MANAGER);
        vm.serializeAddress(j, "weth", WETH);
        vm.serializeAddress(j, "dusd", o.dusd);
        vm.serializeAddress(j, "guard", o.guard);
        vm.serializeAddress(j, "vault", o.vault);
        vm.serializeUint(j, "policyId", o.pid);
        vm.serializeAddress(j, "owner", o.owner);
        vm.serializeAddress(j, "poolCurrency0", o.key.currency0);
        vm.serializeAddress(j, "poolCurrency1", o.key.currency1);
        vm.serializeUint(j, "poolFee", FEE);
        vm.serializeInt(j, "poolTickSpacing", SPACING);
        vm.serializeInt(j, "tickLower", o.tl);
        vm.serializeInt(j, "tickUpper", o.tu);
        string memory out = vm.serializeUint(j, "liquidity", o.liq);
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) vm.writeJson(out, NOTE);
        else console.log("rehearsal: nothing written down");
    }

    /// Writes the record, after a look at what is really on chain.
    function record() external {
        require(block.chainid == 84532, "this is not Base Sepolia");
        string memory n = vm.readFile(NOTE);
        address vault = vm.parseJsonAddress(n, ".vault");
        address guard = vm.parseJsonAddress(n, ".guard");
        DemoCheck.check(vault, guard, vm.parseJsonUint(n, ".policyId"), vm.parseJsonAddress(n, ".owner"));
        require(UniswapGuard(guard).RULES() == 2, "an old guard");
        require(IEPKVaultEmergency(vault).isSpender(PERMIT2), "Permit2 is no spender");
        require(!EPKVault(payable(vault)).isDestination(PERMIT2), "Permit2 is a payee");
        vm.writeFile(RECORD, string.concat(n, "\n"));
        vm.removeFile(NOTE);
        console.log("recorded: vault", vault, "guard", guard);
    }

    function _guard(address dusd) internal returns (UniswapGuard) {
        address[] memory routers = new address[](1);
        routers[0] = UR;
        UniswapGuard.TokenInit[] memory t = new UniswapGuard.TokenInit[](2);
        // testnet feeds update less often than mainnet ones: longer max ages
        t[0] = UniswapGuard.TokenInit(WETH, ETH_USD, 1 days, 0.05e18, 100e8, 100_000e8);
        t[1] = UniswapGuard.TokenInit(dusd, USDC_USD, 2 days, 100e6, 0.9e8, 1.1e8);
        return new UniswapGuard(
            UniswapGuard.Config({
                routers: routers,
                permit2: PERMIT2,
                poolManager: POOL_MANAGER,
                wrappedNative: WETH,
                maxSlippageBps: 100,
                maxDeadline: 10 minutes,
                hooks: new address[](0),
                tokens: t
            })
        );
    }

    function _vault(address me, address owner, address guard, address dusd)
        internal
        returns (EPKVault vault, uint256 pid)
    {
        EPKVault impl = new EPKVault();
        // `me`, not `msg.sender`: that is foundry's default caller here, and nobody could ever list a release
        EPKRegistry registry = new EPKRegistry(me, address(impl), address(0));
        EPKVaultFactory factory = new EPKVaultFactory(address(impl), address(registry));
        address[] memory g = new address[](2);
        g[0] = vm.envAddress("DEMO_GUARDIAN1");
        g[1] = vm.envAddress("DEMO_GUARDIAN2");
        address recovery = vm.envAddress("DEMO_RECOVERY");
        vault = EPKVault(payable(factory.createVault(g, 1 hours, recovery, bytes32("integrations-uniswap-demo"))));

        vault.setAsset(dusd, 10_000e6, 1 days, type(uint128).max);
        vault.setAsset(WETH, 1e18, 1 days, type(uint128).max);
        IEPKVaultEmergency(address(vault)).setSpender(PERMIT2, true); // approvals only; a spender never receives a transfer
        pid = vault.createPolicy(owner, 0, 0, guard);
        vault.setAgent(pid, owner, true, 0);
        vault.setCall(pid, dusd, IERC20.approve.selector, true);
        vault.setCall(pid, WETH, IERC20.approve.selector, true);
        vault.setCall(pid, PERMIT2, PERMIT2_APPROVE, true);
        vault.setCall(pid, UR, UR_EXECUTE, true);
        vault.finalizeSetup();
    }

    function _pool(UniswapGuard guard, address dusd, uint256 poolEth, address refundTo)
        internal
        returns (PoolKeyLike memory key, int24 tl, int24 tu, uint128 liq)
    {
        bool wethFirst = WETH < dusd;
        key = PoolKeyLike(wethFirst ? WETH : dusd, wethFirst ? dusd : WETH, FEE, SPACING, address(0));
        uint256 ethUsd = guard.price(WETH);
        uint256 usdUsd = guard.price(dusd);
        // raw units of currency1 per raw unit of currency0, as Q192
        uint256 priceX192 = wethFirst
            ? Math.mulDiv(ethUsd * 1e6, 2 ** 192, usdUsd * 1e18)
            : Math.mulDiv(usdUsd * 1e18, 2 ** 192, ethUsd * 1e6);
        uint160 sqrtPriceX96 = uint160(Math.sqrt(priceX192));

        V4RangeSeeder seeder = new V4RangeSeeder(POOL_MANAGER);
        IWETH(WETH).deposit{value: poolEth}();
        IERC20(WETH).transfer(address(seeder), poolEth);
        uint256 dusdAmount = Math.mulDiv(poolEth, ethUsd, usdUsd) / 1e12 * 12 / 10;
        IERC20(dusd).transfer(address(seeder), dusdAmount);
        (tl, tu, liq) = seeder.seed(key, sqrtPriceX96, HALF_WIDTH, refundTo);
    }
}
