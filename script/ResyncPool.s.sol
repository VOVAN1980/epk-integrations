// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";

interface IGuardPrice {
    function price(address token) external view returns (uint256);
}

interface IWETH9 {
    function deposit() external payable;
}

/// Swaps in the demo pool until its price reaches a target, then returns what is left to `to`.
contract PoolResyncer {
    IPoolManager public immutable pm;
    address public immutable maker = msg.sender;

    constructor(IPoolManager pm_) {
        pm = pm_;
    }

    function resync(PoolKey calldata key, bool zeroForOne, uint256 maxIn, uint160 targetSqrtPriceX96, address to)
        external
    {
        require(msg.sender == maker, "not yours"); // tokens lie here between two transactions
        pm.unlock(abi.encode(key, zeroForOne, maxIn, targetSqrtPriceX96, to));
        address tokenIn = Currency.unwrap(zeroForOne ? key.currency0 : key.currency1);
        uint256 left = IERC20(tokenIn).balanceOf(address(this));
        if (left != 0) IERC20(tokenIn).transfer(to, left);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(pm), "only PoolManager");
        (PoolKey memory key, bool zeroForOne, uint256 maxIn, uint160 target, address to) =
            abi.decode(data, (PoolKey, bool, uint256, uint160, address));
        BalanceDelta d = pm.swap(key, SwapParams(zeroForOne, -int256(maxIn), target), "");
        (int128 a0, int128 a1) = (d.amount0(), d.amount1());
        _settle(key.currency0, a0, to);
        _settle(key.currency1, a1, to);
        return "";
    }

    function _settle(Currency c, int128 amount, address to) internal {
        if (amount < 0) {
            pm.sync(c);
            IERC20(Currency.unwrap(c)).transfer(address(pm), uint256(uint128(-amount)));
            pm.settle();
        } else if (amount > 0) {
            pm.take(c, to, uint256(uint128(amount)));
        }
    }
}

/// The Base Sepolia demo pool has no arbitrage bots: when ETH moves, its price stays where it was and Uniswap
/// itself refuses the guard's fair minimum (V4TooLittleReceived). This script plays the arbitrage bot once:
/// it moves the pool to the Chainlink price the guard uses, trading from the founder's wallet.
///
///   DEPLOYER_PK=... forge script script/ResyncPool.s.sol --tc ResyncPool --rpc-url https://sepolia.base.org --broadcast
contract ResyncPool is Script {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    IPoolManager constant PM = IPoolManager(0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408);
    address constant WETH = 0x4200000000000000000000000000000000000006;

    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        address me = vm.addr(pk);
        string memory d = vm.readFile("./deployments/base-sepolia.json");
        address DUSD = vm.parseJsonAddress(d, ".dusd");
        address GUARD = vm.parseJsonAddress(d, ".guard");
        PoolKey memory key = PoolKey(Currency.wrap(WETH), Currency.wrap(DUSD), 500, 10, IHooks(address(0)));

        (uint160 nowSqrt,,,) = PM.getSlot0(key.toId());
        uint256 ethUsd = IGuardPrice(GUARD).price(WETH);
        uint256 usdUsd = IGuardPrice(GUARD).price(DUSD);
        // raw dUSD (6 decimals) per raw WETH (18 decimals), as Q192 — same formula as the deploy script
        uint160 target = uint160(Math.sqrt(Math.mulDiv(ethUsd * 1e6, 2 ** 192, usdUsd * 1e18)));
        bool zeroForOne = target < nowSqrt; // ETH got cheaper: sell WETH into the pool
        console.log("sqrtPrice now / target:", nowSqrt, target);
        if (target == nowSqrt) return;

        uint256 maxIn = zeroForOne ? vm.envOr("MAX_WETH", uint256(0.003 ether)) : vm.envOr("MAX_DUSD", uint256(20e6));
        vm.startBroadcast(pk);
        PoolResyncer r = new PoolResyncer(PM);
        if (zeroForOne) {
            IWETH9(WETH).deposit{value: maxIn}();
            IERC20(WETH).transfer(address(r), maxIn);
        } else {
            IERC20(DUSD).transfer(address(r), maxIn);
        }
        r.resync(key, zeroForOne, maxIn, target, me);
        vm.stopBroadcast();

        (uint160 after_,,,) = PM.getSlot0(key.toId());
        console.log("sqrtPrice after:", after_);
    }
}
