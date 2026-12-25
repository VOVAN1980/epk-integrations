// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "v4-periphery/src/libraries/LiquidityAmounts.sol";

import {
    IPoolManagerLike, PoolKeyLike, ModifyLiquidityParamsLike
} from "../test/helpers/V4PoolSeeder.sol";

/// Demo helper: opens a v4 pool on the real PoolManager at a given price and adds liquidity in a range
/// around it, using the tokens this contract holds. Leftover tokens go back to `refundTo`.
contract V4RangeSeeder {
    IPoolManagerLike public immutable pm;
    address public immutable maker = msg.sender;

    constructor(address pm_) {
        pm = IPoolManagerLike(pm_);
    }

    function seed(PoolKeyLike memory key, uint160 sqrtPriceX96, int24 halfWidth, address refundTo)
        external
        returns (int24 tickLower, int24 tickUpper, uint128 liquidity)
    {
        require(msg.sender == maker, "not yours"); // tokens lie here between two transactions
        int24 tick = pm.initialize(key, sqrtPriceX96);
        int24 s = key.tickSpacing;
        tickLower = ((tick - halfWidth) / s) * s;
        tickUpper = ((tick + halfWidth) / s) * s;
        liquidity = LiquidityAmounts.getLiquidityForAmounts(
            sqrtPriceX96,
            TickMath.getSqrtPriceAtTick(tickLower),
            TickMath.getSqrtPriceAtTick(tickUpper),
            IERC20(key.currency0).balanceOf(address(this)) * 99 / 100,
            IERC20(key.currency1).balanceOf(address(this)) * 99 / 100
        );
        pm.unlock(abi.encode(key, tickLower, tickUpper, int256(uint256(liquidity))));
        _refund(key.currency0, refundTo);
        _refund(key.currency1, refundTo);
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

    function _refund(address token, address to) internal {
        uint256 b = IERC20(token).balanceOf(address(this));
        if (b != 0) IERC20(token).transfer(to, b);
    }
}
