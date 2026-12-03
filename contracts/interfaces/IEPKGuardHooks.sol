// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice The hooks an EPK vault calls on a guard (same ABI as IEPKGuard in ibiti-epk-core).
///         Vault 2.1.0+: `validate` once per call before the batch runs, `afterBatch` once after it.
///         `validateFor` / `afterBatchFor` are the same hooks when the guard sits inside a CompositeGuard.
interface IEPKGuardHooks {
    function validate(uint256 policyId, address owner, address agent, address target, uint256 value, bytes calldata data)
        external;

    function validateFor(
        address vault,
        uint256 policyId,
        address signer,
        address agent,
        address target,
        uint256 value,
        bytes calldata data
    ) external;

    function afterBatch(uint256 policyId) external;

    function afterBatchFor(address vault, uint256 policyId) external;
}

interface IVersionedVaultLike {
    /// @return version major * 10_000 + minor * 100 + patch
    function vaultVersion() external view returns (uint64 version);
}

interface IChainlinkFeed {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface IERC20Like {
    function decimals() external view returns (uint8);
    function balanceOf(address account) external view returns (uint256);
}
