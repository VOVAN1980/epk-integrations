// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {EPKVault} from "epk/v2/EPKVault.sol";
import {EPKRegistry} from "epk/v2/EPKRegistry.sol";

/// What must be true on chain before a demo vault is written into deployments/.
library DemoCheck {
    function check(address vaultAddress, address guard, uint256 policyId, address owner) internal {
        require(vaultAddress.code.length != 0 && guard.code.length != 0, "nothing is deployed there");
        EPKVault vault = EPKVault(payable(vaultAddress));
        require(vault.vaultVersion() == new EPKVault().vaultVersion(), "the vault runs another release");
        require(vault.setupDone(), "the setup is not finished");
        require(vault.admin() == owner, "another admin");
        require(vault.recovery() != address(0), "no recovery key");
        (address signer,,,,, address validator,,) = vault.policies(policyId);
        require(signer == owner && validator == guard, "the policy does not ask this guard");
        EPKRegistry registry = EPKRegistry(vault.registry());
        require(registry.owner() == owner, "nobody could list a release for this vault");
    }
}
