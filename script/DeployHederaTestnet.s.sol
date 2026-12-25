// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";

import {EPKVault} from "epk/v2/EPKVault.sol";
import {EPKVaultFactory} from "epk/v2/EPKVaultFactory.sol";
import {EPKRegistry} from "epk/v2/EPKRegistry.sol";

import {HederaGuard} from "../contracts/hedera/HederaGuard.sol";
import {DemoCheck} from "./DemoCheck.sol";

/// Live demo on Hedera testnet: a real EPK vault (ibiti-epk-core 2.4.2, unchanged) guarded by HederaGuard.
/// The HTS token (HUSD) is created first with the Hedera SDK (script/hedera/setup.mjs). The founder's wallet
/// (DEMO_OWNER) is the policy signer, the agent and the only payout destination.
///
/// The script makes no call to a system contract or to the HTS token, so the relay's simulation works.
///
///   DEPLOYER_PK=... DEMO_OWNER=0x... DEMO_GUARDIAN1=0x... DEMO_GUARDIAN2=0x... DEMO_RECOVERY=0x... HUSD=0x... \
///   forge script script/DeployHederaTestnet.s.sol --tc DeployHederaTestnet --rpc-url https://testnet.hashio.io/api --broadcast
///   forge script script/DeployHederaTestnet.s.sol --tc DeployHederaTestnet --rpc-url https://testnet.hashio.io/api --sig "record()"
///
/// The first command only leaves a note; `record()` looks at what is really on chain and then writes the record. A
/// rehearsal (without --broadcast) writes nothing.
contract DeployHederaTestnet is Script {
    string constant RECORD = "./deployments/hedera-testnet.json";
    string constant NOTE = "./deployments/hedera-testnet.next.json";

    address constant HTS = address(0x167);
    address constant ACCOUNT_SERVICE = address(0x16a);

    bytes4 constant HTS_ASSOCIATE_TOKEN = 0x49146bde;
    bytes4 constant HTS_TRANSFER_TOKEN = 0xeca36917;
    bytes4 constant HTS_APPROVE = 0xe1f21c67;
    bytes4 constant HAS_HBAR_APPROVE = 0xa0918464;
    bytes4 constant ERC20_TRANSFER = 0xa9059cbb;
    bytes4 constant FACADE_ASSOCIATE = 0x0a754de6;

    uint256 constant TINYBAR = 1; // inside the EVM, HBAR amounts are tinybars (1 HBAR = 1e8)
    uint256 constant HBAR = 1e8 * TINYBAR;

    function run() external {
        require(block.chainid == 296, "this is not Hedera testnet");
        uint256 pk = vm.envUint("DEPLOYER_PK");
        address owner = vm.envAddress("DEMO_OWNER");
        address husd = vm.envAddress("HUSD");
        uint256 capCents = vm.envOr("CAP_CENTS", uint256(50)); // $0.50 of HBAR per batch
        // a transaction's value is in weibars (18 decimals) on the JSON-RPC side: 10e18 = 10 HBAR
        uint256 fundWeibars = vm.envOr("VAULT_HBAR_WEIBARS", uint256(10e18));

        vm.startBroadcast(pk);
        address[] memory listed = new address[](1);
        listed[0] = husd;
        HederaGuard guard = new HederaGuard(listed, capCents);
        (EPKVault vault, uint256 pid) = _vault(vm.addr(pk), owner, address(guard), husd);
        (bool ok,) = payable(address(vault)).call{value: fundWeibars}("");
        require(ok, "fund");
        vm.stopBroadcast();

        string memory j = "deploy";
        vm.serializeUint(j, "chainId", block.chainid);
        vm.serializeAddress(j, "husd", husd);
        vm.serializeAddress(j, "guard", address(guard));
        vm.serializeAddress(j, "vault", address(vault));
        vm.serializeUint(j, "policyId", pid);
        vm.serializeUint(j, "capUsdCents", capCents);
        string memory out = vm.serializeAddress(j, "owner", owner);
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) vm.writeJson(out, NOTE);
        else console.log("rehearsal: nothing written down");
    }

    /// Writes the record, after a look at what is really on chain.
    function record() external {
        require(block.chainid == 296, "this is not Hedera testnet");
        string memory n = vm.readFile(NOTE);
        address vault = vm.parseJsonAddress(n, ".vault");
        address guard = vm.parseJsonAddress(n, ".guard");
        DemoCheck.check(vault, guard, vm.parseJsonUint(n, ".policyId"), vm.parseJsonAddress(n, ".owner"));
        require(HederaGuard(guard).RULES() == 2, "an old guard");
        require(HederaGuard(guard).isListedToken(vm.parseJsonAddress(n, ".husd")), "hUSD is not listed");
        vm.writeFile(RECORD, string.concat(n, "\n"));
        vm.removeFile(NOTE);
        console.log("recorded: vault", vault, "guard", guard);
    }

    function _vault(address me, address owner, address guard, address husd)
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
        vault = EPKVault(payable(factory.createVault(g, 1 hours, recovery, bytes32("integrations-hedera-demo"))));

        vault.setAsset(address(0), uint128(100 * HBAR), 1 days, type(uint128).max); // HBAR
        vault.setAsset(husd, 10_000e6, 1 days, type(uint128).max);
        vault.addDestination(owner);

        pid = vault.createPolicy(owner, 0, uint128(100 * HBAR), guard);
        vault.setAgent(pid, owner, true, 0);
        // The vault allowlists target + selector; HederaGuard reads the arguments.
        vault.setCall(pid, HTS, HTS_ASSOCIATE_TOKEN, true);
        vault.setCall(pid, HTS, HTS_TRANSFER_TOKEN, true);
        vault.setCall(pid, HTS, HTS_APPROVE, true);
        vault.setCall(pid, ACCOUNT_SERVICE, HAS_HBAR_APPROVE, true);
        vault.setCall(pid, husd, ERC20_TRANSFER, true);
        vault.setCall(pid, husd, FACADE_ASSOCIATE, true);
        vault.setCall(pid, owner, bytes4(0), true); // plain HBAR payouts to the owner
        vault.finalizeSetup();
    }
}
