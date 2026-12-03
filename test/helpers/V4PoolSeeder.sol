// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

struct PoolKeyLike {
    address currency0;
    address currency1;
    uint24 fee;
    int24 tickSpacing;
    address hooks;
}

struct ModifyLiquidityParamsLike {
    int24 tickLower;
    int24 tickUpper;
    int256 liquidityDelta;
    bytes32 salt;
}

/// Minimal slice of the Uniswap v4 PoolManager (v4-core IPoolManager) used by the tests.
interface IPoolManagerLike {
    function initialize(PoolKeyLike memory key, uint160 sqrtPriceX96) external returns (int24 tick);
    function unlock(bytes calldata data) external returns (bytes memory);
    function modifyLiquidity(PoolKeyLike memory key, ModifyLiquidityParamsLike memory params, bytes calldata hookData)
        external
        returns (int256 callerDelta, int256 feesAccrued);
    function sync(address currency) external;
    function settle() external payable returns (uint256 paid);
}

/// Test helper: creates a v4 pool on the real PoolManager and adds full-range liquidity to it.
contract V4PoolSeeder {
    IPoolManagerLike public immutable pm;

    constructor(address pm_) {
        pm = IPoolManagerLike(pm_);
    }

    function seed(PoolKeyLike memory key, uint160 sqrtPriceX96, int24 tickLower, int24 tickUpper, int256 liquidity)
        external
    {
        pm.initialize(key, sqrtPriceX96);
        pm.unlock(abi.encode(key, tickLower, tickUpper, liquidity));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(pm), "only PoolManager");
        (PoolKeyLike memory key, int24 tl, int24 tu, int256 liq) = abi.decode(data, (PoolKeyLike, int24, int24, int256));
        (int256 delta,) = pm.modifyLiquidity(key, ModifyLiquidityParamsLike(tl, tu, liq, bytes32(0)), "");
        _pay(key.currency0, int128(delta >> 128));
        _pay(key.currency1, int128(delta));
        return "";
    }

    function _pay(address currency, int128 d) internal {
        if (d >= 0) return;
        pm.sync(currency);
        IERC20(currency).transfer(address(pm), uint256(uint128(-d)));
        pm.settle();
    }
}
