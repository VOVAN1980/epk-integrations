// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";

import {EPKVault} from "epk/v2/EPKVault.sol";
import {CompositeGuard} from "epk/v2/guards/CompositeGuard.sol";
import {ThreatFeedGuard} from "epk/v2/guards/ThreatFeedGuard.sol";

import {UniswapGuard} from "../contracts/uniswap/UniswapGuard.sol";
import {PoolResyncer} from "../script/ResyncPool.s.sol";
import {UniswapForkBase, IPermit2Like} from "./helpers/UniswapForkBase.sol";
import {V4PoolSeeder, PoolKeyLike} from "./helpers/V4PoolSeeder.sol";

/// The less usual commands, amounts and encodings, and the guard next to others. Same fork, same vault.
contract UniswapGuardEdgesTest is UniswapForkBase {
    // ------------------------------------------------------------------ the other swap commands

    function _hop(address other) internal pure returns (UniswapGuard.PathKey[] memory p) {
        p = new UniswapGuard.PathKey[](1);
        p[0] = UniswapGuard.PathKey(other, V4_FEE, V4_SPACING, address(0), "");
    }

    function test_v4_pathExactIn() public {
        _seedV4Pool();
        uint128 amountIn = 1_000e6;
        uint128 min = uint128(guard.minimumOut(USDC, WETH, amountIn));
        uint256 had = IERC20(WETH).balanceOf(address(vault));
        // one hop, then USDC -> WETH -> USDC -> WETH
        bytes memory swap = abi.encode(UniswapGuard.V4ExactIn(USDC, _hop(WETH), new uint256[](0), amountIn, min));
        _exec(pid, OP_PK, _batch(USDC, amountIn, _v4Call(A_IN, swap, amountIn)));
        UniswapGuard.PathKey[] memory p = new UniswapGuard.PathKey[](3);
        (p[0], p[1], p[2]) = (_hop(WETH)[0], _hop(USDC)[0], _hop(WETH)[0]);
        swap = abi.encode(UniswapGuard.V4ExactIn(USDC, p, new uint256[](0), amountIn, min));
        _exec(pid, OP_PK, _batch(USDC, amountIn, _v4Call(A_IN, swap, amountIn)));
        assertGe(IERC20(WETH).balanceOf(address(vault)) - had, 2 * uint256(min));
    }

    function test_v4_exactOut() public {
        _seedV4Pool();
        uint128 out = 0.1e18;
        uint128 max = uint128(guard.maximumIn(USDC, WETH, out));
        uint256 had = IERC20(WETH).balanceOf(address(vault));
        bytes memory swap =
            abi.encode(UniswapGuard.V4ExactOutSingle(_guardKey(_v4Key(address(0))), false, out, max, 0, ""));
        _exec(pid, OP_PK, _batch(USDC, max, _v4Call(A_OUT_SINGLE, swap, max)));
        assertEq(IERC20(WETH).balanceOf(address(vault)) - had, out);
        // as a path: path[0] is the input token
        swap = abi.encode(UniswapGuard.V4ExactOut(WETH, _hop(USDC), new uint256[](0), out, max));
        _exec(pid, OP_PK, _batch(USDC, max, _v4Call(A_OUT, swap, max)));
        assertEq(IERC20(WETH).balanceOf(address(vault)) - had, 2 * uint256(out));
    }

    function test_v2_exactOut() public {
        uint256 out = 0.01e18;
        uint256 max = guard.maximumIn(USDC, WETH, out);
        address[] memory path = new address[](2);
        (path[0], path[1]) = (USDC, WETH);
        uint256 had = IERC20(WETH).balanceOf(address(vault));
        bytes memory input = abi.encode(MSG_SENDER, out, max, path, true, new uint256[](0));
        _exec(pid, OP_PK, _batch(USDC, max, _exec1(V2_OUT, input)));
        assertGe(IERC20(WETH).balanceOf(address(vault)) - had, out);
    }

    /// Exact output from a v4 pool that cannot deliver it: nobody pays the maximum for crumbs.
    function test_v4_exactOutFromAThinPool() public {
        V4PoolSeeder s = new V4PoolSeeder(POOL_MANAGER);
        deal(WETH, address(s), 600e18);
        deal(USDC, address(s), 1_000_000e6);
        PoolKeyLike memory key = PoolKeyLike(WETH, USDC, 778, V4_SPACING, address(0));
        s.seed(key, uint160(3_160_000_000_000_000_000_000_000), -204_000, -200_000, 1e12); // a crumb of liquidity
        uint128 out = 5e18;
        uint128 max = uint128(guard.maximumIn(USDC, WETH, out));
        bytes memory swap = abi.encode(UniswapGuard.V4ExactOutSingle(_guardKey(key), false, out, max, 0, ""));
        EPKVault.Call[] memory c = _batch(USDC, max, _v4Call(A_OUT_SINGLE, swap, max));
        (uint256 deadline, bytes memory sig) = _sign(pid, OP_PK, c);
        vm.expectRevert();
        vm.prank(vm.addr(OP_PK));
        vault.execute(pid, c, deadline, sig, "");
    }

    // ------------------------------------------------------------------ odd amounts, commands, recipients

    /// 0 and 2^255 mean "already paid", "whole balance" or "open delta" to the router.
    function test_attack_sentinelAmounts() public {
        uint256 whole = 1 << 255;
        bytes memory path = abi.encodePacked(USDC, uint24(500), WETH);
        bytes4 tooLarge = UniswapGuard.AmountTooLarge.selector;
        bytes4 bad = UniswapGuard.BadAmount.selector;
        _execFails(_batch(USDC, 1e6, _exec1(V3_IN, _v3In(MSG_SENDER, whole, whole, path, true))), tooLarge);
        _execFails(_batch(USDC, 1e6, _exec1(V2_IN, _v2In(MSG_SENDER, whole, whole, USDC, WETH))), tooLarge);
        _execFails(_batch(USDC, 1e6, _exec1(V2_IN, _v2In(MSG_SENDER, 0, 1, USDC, WETH))), bad);
        UniswapGuard.PoolKey memory k = _guardKey(_v4Key(address(0)));
        bytes memory swap = abi.encode(UniswapGuard.V4ExactInSingle(k, false, 0, 1, 0, ""));
        _execFails(_batch(USDC, 1e6, _v4Call(A_IN_SINGLE, swap, 1e6)), bad);
        swap = abi.encode(UniswapGuard.V4ExactOutSingle(k, false, 0, 1e6, 0, ""));
        _execFails(_batch(USDC, 1e6, _v4Call(A_OUT_SINGLE, swap, 1e6)), bad);
    }

    /// The output left in the router, every other command there is, and a recipient with dirty upper bits.
    function test_attack_otherRecipientsAndCommands() public {
        uint256 min = guard.minimumOut(USDC, WETH, 1_000e6);
        bytes memory toRouter = _usdcToWethV3(ADDRESS_THIS, 1_000e6, min);
        _execFails(_batch(USDC, 1_000e6, toRouter), UniswapGuard.RecipientNotVault.selector);
        for (uint256 c = 0; c < 256; c++) {
            if (c == V3_IN || c == V3_OUT || c == V2_IN || c == V2_OUT || c == V4) continue;
            bytes memory call_ = _exec1(uint8(c), abi.encode(attacker, uint256(1), uint256(1), uint256(1)));
            vm.expectRevert(
                c < 128
                    ? abi.encodeWithSelector(UniswapGuard.UnsupportedCommand.selector, uint8(c))
                    : abi.encodeWithSelector(UniswapGuard.AllowRevertNotAllowed.selector)
            );
            vm.prank(address(vault));
            guard.validate(0, address(0), address(0), UR, 0, call_);
        }
        uint256 dirtyVault = (uint256(1) << 200) | uint256(uint160(address(vault)));
        bytes memory path = abi.encodePacked(USDC, uint24(500), WETH);
        bytes memory dirty = _exec1(V3_IN, abi.encode(dirtyVault, uint256(1_000e6), min, path, true, new uint256[](0)));
        vm.expectRevert();
        vm.prank(address(vault));
        guard.validate(0, address(0), address(0), UR, 0, dirty);
    }

    // ------------------------------------------------------------------ notes on a batch

    /// The guard keeps its notes per caller and vault: a stranger's notes do not touch the vault's.
    function test_attack_strangerWritesNotes() public {
        uint256 min = guard.minimumOut(WETH, USDC, 1e18);
        bytes memory path = abi.encodePacked(WETH, uint24(500), USDC);
        bytes memory sellWeth = _exec1(V3_IN, _v3In(MSG_SENDER, 1e18, min, path, true));
        vm.startPrank(attacker);
        guard.validateFor(address(vault), 0, address(0), address(0), UR, 0, sellWeth); // "this vault has sold WETH"
        vm.expectPartialRevert(UniswapGuard.BalanceCheckFailed.selector); // his own notes, his own check
        guard.afterBatchFor(address(vault), 0);
        vm.stopPrank();
        min = guard.minimumOut(USDC, WETH, 1_000e6);
        _exec(pid, OP_PK, _batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, min)));
    }

    /// Back in the NEXT batch is a trade of its own: both ways are charged in full.
    function test_backInTheNextBatch_isChargedInFull() public {
        uint256 usdc = 5_000e6;
        uint256 weth = guard.minimumOut(USDC, WETH, usdc);
        (uint256 a, uint256 b) = (vault.availableToSpend(USDC), vault.availableToSpend(WETH));
        _exec(pid, OP_PK, _batch(USDC, usdc, _usdcToWethV3(MSG_SENDER, usdc, weth)));
        bytes memory path = abi.encodePacked(WETH, uint24(500), USDC);
        bytes memory back = _v3In(MSG_SENDER, weth, guard.minimumOut(WETH, USDC, weth), path, true);
        _exec(pid, OP_PK, _batch(WETH, weth, _exec1(V3_IN, back)));
        assertEq(a - vault.availableToSpend(USDC), usdc);
        assertEq(b - vault.availableToSpend(WETH), weth);
    }

    /// A wrap is booked on both sides, so it cannot stand in for a swap that delivered nothing.
    function test_attack_wrapHidesAShortSwap() public {
        uint256 min = guard.minimumOut(USDC, WETH, 1_000e6);
        vm.startPrank(address(vault));
        guard.validate(0, address(0), address(0), UR, 0, _usdcToWethV3(MSG_SENDER, 1_000e6, min));
        guard.validate(0, address(0), address(0), WETH, 1 ether, abi.encodeWithSignature("deposit()"));
        vm.stopPrank();
        // the swap "ran" but brought nothing; only the wrap did
        deal(USDC, address(vault), IERC20(USDC).balanceOf(address(vault)) - 1_000e6);
        deal(WETH, address(vault), IERC20(WETH).balanceOf(address(vault)) + 1 ether);
        vm.deal(address(vault), address(vault).balance - 1 ether);
        vm.expectPartialRevert(UniswapGuard.BalanceCheckFailed.selector);
        vm.prank(address(vault));
        guard.afterBatch(0);
    }

    // ------------------------------------------------------------------ next to a ThreatFeedGuard

    ThreatFeedGuard feed;

    function _withFeed(address blockedAddress) internal {
        feed = new ThreatFeedGuard(address(this), 1 days);
        address[] memory kids = new address[](2);
        (kids[0], kids[1]) = (address(feed), address(guard));
        _deployVault(address(new CompositeGuard(kids, new bool[](2))));
        deal(USDC, address(vault), 50_000e6);
        address[] memory list = new address[](1);
        list[0] = blockedAddress;
        feed.blockAddresses(list, "exploited");
    }

    /// V2_SWAP_EXACT_IN whose path starts one byte later than usual. The router decodes it just as well.
    function _v2InShifted(uint256 amountIn, uint256 minOut, address a, address b) internal pure returns (bytes memory) {
        return abi.encodePacked(
            abi.encodePacked(uint256(uint160(MSG_SENDER)), amountIn, minOut, uint256(0xc1), uint256(1), uint256(0x121)),
            bytes1(0),
            uint256(2),
            uint256(uint160(a)),
            uint256(uint160(b)),
            uint256(0)
        );
    }

    function test_attack_blockedTokenInAShiftedV2Path() public {
        _withFeed(WETH);
        uint256 min = guard.minimumOut(USDC, WETH, 100e6);
        bytes memory plain = _exec1(V2_IN, _v2In(MSG_SENDER, 100e6, min, USDC, WETH));
        _execFails(_batch(USDC, 100e6, plain), ThreatFeedGuard.BlockedAddress.selector);
        // one byte further on the feed sees nothing: this guard refuses the encoding
        bytes memory shifted = _exec1(V2_IN, _v2InShifted(100e6, min, USDC, WETH));
        assertFalse(feed.isCallBlocked(UR, shifted));
        _execFails(_batch(USDC, 100e6, shifted), UniswapGuard.BadEncoding.selector);
    }

    function test_attack_blockedTokenInAShiftedV4Swap() public {
        _withFeed(WETH);
        _seedV4Pool();
        uint128 amountIn = 1_000e6;
        uint128 min = uint128(guard.minimumOut(USDC, WETH, amountIn));
        bytes memory swap =
            abi.encode(UniswapGuard.V4ExactInSingle(_guardKey(_v4Key(address(0))), false, amountIn, min, 0, ""));
        bytes[] memory params = new bytes[](3);
        (params[0], params[1], params[2]) = (swap, abi.encode(USDC, uint256(amountIn)), abi.encode(WETH, uint256(min)));
        bytes memory input = abi.encode(abi.encodePacked(A_IN_SINGLE, A_SETTLE_ALL, A_TAKE_ALL), params);
        _execFails(_batch(USDC, amountIn, _exec1(V4, input)), ThreatFeedGuard.BlockedAddress.selector);

        // the whole input of the command one byte further on
        bytes memory shifted = abi.encodePacked(
            abi.encodePacked(UR_EXECUTE, uint256(0x60), uint256(0xa0), _now() + 5 minutes),
            abi.encodePacked(uint256(1), bytes32(bytes1(V4)), uint256(1), uint256(0x21)),
            bytes1(0),
            input.length,
            input
        );
        _execFails(_batch(USDC, amountIn, shifted), UniswapGuard.BadEncoding.selector);

        // only the parameters of the swap action one byte further on
        bytes memory body = new bytes(swap.length - 32);
        for (uint256 i = 0; i < body.length; i++) {
            body[i] = swap[i + 32];
        }
        params[0] = abi.encodePacked(uint256(0x21), bytes1(0), body);
        input = abi.encode(abi.encodePacked(A_IN_SINGLE, A_SETTLE_ALL, A_TAKE_ALL), params);
        vm.expectRevert(UniswapGuard.BadEncoding.selector);
        vm.prank(address(vault));
        guard.validate(0, address(0), address(0), UR, 0, _exec1(V4, input));
    }

    // ------------------------------------------------------------------ setup mistakes, helpers

    function test_mistypedWrappedNativeIsRefused() public {
        address[] memory routers = new address[](1);
        routers[0] = UR;
        UniswapGuard.TokenInit[] memory t = new UniswapGuard.TokenInit[](2);
        t[0] = UniswapGuard.TokenInit(WETH, ETH_USD, 1 hours, 10e18, 100e8, 100_000e8);
        t[1] = UniswapGuard.TokenInit(USDC, USDC_USD, 25 hours, 20_000e6, 0.9e8, 1.1e8);
        vm.expectRevert(UniswapGuard.BadConfig.selector);
        new UniswapGuard(
            UniswapGuard.Config(routers, PERMIT2, POOL_MANAGER, address(0xBEEF), 100, 10 minutes, new address[](0), t)
        );
    }

    /// The demo script leaves tokens in its helper between two transactions: only its maker may use it.
    function test_attack_strangerUsesTheResyncer() public {
        PoolResyncer r = new PoolResyncer(IPoolManager(POOL_MANAGER));
        PoolKey memory key = PoolKey(Currency.wrap(WETH), Currency.wrap(USDC), V4_FEE, V4_SPACING, IHooks(address(0)));
        vm.expectRevert("not yours");
        vm.prank(attacker);
        r.resync(key, true, 1e9, 4295128740, attacker);
    }
}
