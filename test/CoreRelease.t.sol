// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";

import {EPKVault} from "epk/v2/EPKVault.sol";
import {EPKVaultFactory} from "epk/v2/EPKVaultFactory.sol";
import {EPKRegistry} from "epk/v2/EPKRegistry.sol";

/// This repository tests the EPK core as it was released: same compiler, same settings, same size.
/// (forge does not enforce the size limit of real chains, so a vault that grew too large would go unnoticed here.)
contract CoreReleaseTest is Test {
    function test_theCoreIsBuiltAsReleased() public {
        EPKVault impl = new EPKVault();
        uint256 v = impl.vaultVersion();
        string memory name = string.concat(vm.toString(v / 10_000), ".", vm.toString(v / 100 % 100), ".", vm.toString(v % 100));
        string memory r =
            vm.readFile(string.concat("./lib/ibiti-epk-core/deployments/release-", name, ".json"));
        assertEq(vm.parseJsonString(r, ".version"), name);

        EPKRegistry registry = new EPKRegistry(address(this), address(impl), address(0));
        EPKVaultFactory factory = new EPKVaultFactory(address(impl), address(registry));
        assertEq(address(impl).code.length, vm.parseJsonUint(r, ".runtimeBytes.EPKVault"));
        assertEq(address(registry).code.length, vm.parseJsonUint(r, ".runtimeBytes.EPKRegistry"));
        assertEq(address(factory).code.length, vm.parseJsonUint(r, ".runtimeBytes.EPKVaultFactory"));
        assertLe(address(impl).code.length, 24_576, "a real chain refuses larger contracts");
    }
}
