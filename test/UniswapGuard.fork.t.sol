// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {EPKVault, IEPKVaultEmergency} from "epk/v2/EPKVault.sol";

import {UniswapGuard} from "../contracts/uniswap/UniswapGuard.sol";
import {UniswapForkBase, IPermit2Like} from "./helpers/UniswapForkBase.sol";

/// Allowed trades and attacks, on a fork of Base mainnet (setup: test/helpers/UniswapForkBase.sol).
contract UniswapGuardForkTest is UniswapForkBase {

    // ================================================================== allowed trades

    function test_v3_exactIn_swap() public {
        uint256 amountIn = 1_000e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        uint256 wethBefore = IERC20(WETH).balanceOf(address(vault));

        _exec(pid, OP_PK, _batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut)));

        uint256 got = IERC20(WETH).balanceOf(address(vault)) - wethBefore;
        assertGe(got, minOut, "at least the fair price minus 1 %");
        assertEq(IERC20(USDC).allowance(address(vault), PERMIT2), 0, "no allowance survives");
        (uint160 left,,) = IPermit2Like(PERMIT2).allowance(address(vault), USDC, UR);
        assertEq(left, 0, "no Permit2 allowance survives");
        emit log_named_decimal_uint("v3: WETH received for 1,000 USDC", got, 18);
        emit log_named_decimal_uint("v3: guaranteed minimum", minOut, 18);
    }

    function test_v3_exactOut_swap() public {
        uint256 amountOut = 0.1e18;
        uint256 maxIn = guard.maximumIn(USDC, WETH, amountOut);
        uint256 usdcBefore = IERC20(USDC).balanceOf(address(vault));
        bytes memory path = abi.encodePacked(WETH, uint24(500), USDC); // exact output: reversed
        bytes memory call_ =
            _exec1(V3_OUT, abi.encode(MSG_SENDER, amountOut, maxIn, path, true, new uint256[](0)));

        _exec(pid, OP_PK, _batch(USDC, maxIn, call_));

        assertLe(usdcBefore - IERC20(USDC).balanceOf(address(vault)), maxIn);
    }

    function test_v2_exactIn_swap() public {
        uint256 amountIn = 100e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        uint256 wethBefore = IERC20(WETH).balanceOf(address(vault));

        _exec(pid, OP_PK, _batch(USDC, amountIn, _exec1(V2_IN, _v2In(MSG_SENDER, amountIn, minOut, USDC, WETH))));

        assertGe(IERC20(WETH).balanceOf(address(vault)) - wethBefore, minOut);
    }

    function test_v4_exactIn_swap() public {
        _seedV4Pool();
        uint128 amountIn = 1_000e6;
        uint128 minOut = uint128(guard.minimumOut(USDC, WETH, amountIn));
        uint256 wethBefore = IERC20(WETH).balanceOf(address(vault));

        _exec(pid, OP_PK, _batch(USDC, amountIn, _v4SwapIn(_v4Key(address(0)), amountIn, minOut, A_TAKE_ALL, address(0))));

        uint256 got = IERC20(WETH).balanceOf(address(vault)) - wethBefore;
        assertGe(got, minOut);
        emit log_named_decimal_uint("v4: WETH received for 1,000 USDC", got, 18);
    }

    /// An AI agent with a short-lived session key trades inside the envelope the owner set.
    function test_aiAgentSession_swap() public {
        uint256 sid = _openSession(ENV);
        uint256 amountIn = 500e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        _exec(sid, AGENT_PK, _batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut)));
    }

    // ================================================================== attacks (all refused)

    // 1. swap the vault's tokens and send the output to the attacker
    function test_attack_outputToAttacker() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        _execFails(_batch(USDC, 1_000e6, _usdcToWethV3(attacker, 1_000e6, minOut)), UniswapGuard.RecipientNotVault.selector);
    }

    // 2. sell at any price (minimum out = 1): sandwich bait
    function test_attack_noSlippageProtection() public {
        _execFails(_batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, 1)), UniswapGuard.PriceTooLow.selector);
    }

    // 3. overpay on an exact-output swap
    function test_attack_overpayExactOutput() public {
        uint256 maxIn = guard.maximumIn(USDC, WETH, 0.1e18) * 2;
        bytes memory path = abi.encodePacked(WETH, uint24(500), USDC);
        bytes memory c = _exec1(V3_OUT, abi.encode(MSG_SENDER, uint256(0.1e18), maxIn, path, true, new uint256[](0)));
        _execFails(_batch(USDC, maxIn, c), UniswapGuard.PriceTooHigh.selector);
    }

    // 4. route through a worthless token
    function test_attack_junkTokenInPath() public {
        bytes memory path = abi.encodePacked(USDC, uint24(500), address(junk), uint24(500), WETH);
        bytes memory c = _exec1(V3_IN, _v3In(MSG_SENDER, 1_000e6, 1e18, path, true));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.TokenNotAllowed.selector);
    }

    // 5. a v4 pool with an unknown hook (hooks can take a cut of every swap)
    function test_attack_v4UnknownHook() public {
        address evilHook = makeAddr("evilHook");
        uint128 minOut = uint128(guard.minimumOut(USDC, WETH, 1_000e6));
        bytes memory c = _v4SwapIn(_v4Key(evilHook), 1_000e6, minOut, A_TAKE_ALL, address(0));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.HookNotAllowed.selector);
    }

    // 6. v4: take the swap output to the attacker instead of TAKE_ALL to the vault
    function test_attack_v4TakeToAttacker() public {
        uint128 minOut = uint128(guard.minimumOut(USDC, WETH, 1_000e6));
        bytes memory c = _v4SwapIn(_v4Key(address(0)), 1_000e6, minOut, A_TAKE, attacker);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedV4Action.selector);
    }

    // 7. swap into the router, then SWEEP / TRANSFER it out
    function test_attack_sweepFromRouter() public {
        bytes memory c = _exec1(SWEEP, abi.encode(WETH, attacker, uint256(0)));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCommand.selector);
        c = _exec1(TRANSFER, abi.encode(WETH, attacker, uint256(1)));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCommand.selector);
    }

    // 8. hide commands in a sub-plan
    function test_attack_subPlan() public {
        bytes[] memory inner = new bytes[](1);
        inner[0] = abi.encode(WETH, attacker, uint256(0));
        bytes memory c = _exec1(SUB_PLAN, abi.encode(abi.encodePacked(SWEEP), inner));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCommand.selector);
    }

    // 9. a swap marked "may fail" (it would then pull tokens without a result being guaranteed)
    function test_attack_allowRevertFlag() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _v3In(MSG_SENDER, 1_000e6, minOut, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory c = abi.encodeWithSelector(UR_EXECUTE, abi.encodePacked(V3_IN | 0x80), inputs, _now() + 5 minutes);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.AllowRevertNotAllowed.selector);
    }

    // 10. spend whatever the router holds instead of the vault's own tokens
    function test_attack_payerNotVault() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        bytes memory c = _exec1(V3_IN, _v3In(MSG_SENDER, 1_000e6, minOut, abi.encodePacked(USDC, uint24(500), WETH), false));
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.PayerNotVault.selector);
    }

    // 11. give the Permit2 allowance to the attacker
    function test_attack_permit2ToAttacker() public {
        EPKVault.Call[] memory c = _batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, 1));
        c[1] = EPKVault.Call(
            PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (USDC, attacker, uint160(1_000e6), uint48(_now() + 5 minutes)))
        );
        _execFails(c, UniswapGuard.Permit2ToNonRouter.selector);
    }

    // 12. a Permit2 allowance that lasts a year (pulled later)
    function test_attack_longPermit2Allowance() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        EPKVault.Call[] memory c = _batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, minOut));
        c[1] = EPKVault.Call(
            PERMIT2, 0, abi.encodeCall(IPermit2Like.approve, (USDC, UR, uint160(1_000e6), uint48(_now() + 365 days)))
        );
        _execFails(c, UniswapGuard.BadDeadline.selector);
    }

    // 13. sign now, run much later
    function test_attack_farDeadline() public {
        uint256 minOut = guard.minimumOut(USDC, WETH, 1_000e6);
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _v3In(MSG_SENDER, 1_000e6, minOut, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory c = abi.encodeWithSelector(UR_EXECUTE, abi.encodePacked(V3_IN), inputs, _now() + 30 days);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.BadDeadline.selector);
        c = abi.encodeWithSelector(UR_EXECUTE_NO_DEADLINE, abi.encodePacked(V3_IN), inputs);
        _execFails(_batch(USDC, 1_000e6, c), UniswapGuard.UnsupportedCall.selector);
    }

    // 14. one oversized trade
    function test_attack_tooLargeTrade() public {
        uint256 amountIn = 30_000e6; // cap is 20,000 USDC per swap
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        _execFails(_batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut)), UniswapGuard.AmountTooLarge.selector);
    }

    // 15. trade on a stale price
    function test_attack_stalePrice() public {
        vm.warp(_now() + 2 days);
        _execFails(_batch(USDC, 1_000e6, _usdcToWethV3(MSG_SENDER, 1_000e6, 1e18)), UniswapGuard.StalePrice.selector);
    }

    // 16. swap, then move the output out in the same batch: the after-batch check sees the real result
    function test_attack_moveOutputAfterSwap() public {
        uint256 amountIn = 1_000e6;
        uint256 minOut = guard.minimumOut(USDC, WETH, amountIn);
        EPKVault.Call[] memory b = _batch(USDC, amountIn, _usdcToWethV3(MSG_SENDER, amountIn, minOut));
        EPKVault.Call[] memory c = new EPKVault.Call[](6);
        for (uint256 i = 0; i < 5; i++) {
            c[i] = b[i];
        }
        c[5] = EPKVault.Call(WETH, 0, abi.encodeCall(IERC20.transfer, (friend, minOut)));
        _execFails(c, UniswapGuard.BalanceCheckFailed.selector);
    }

    // 17. an AI agent session WITHOUT a guard cannot reach the router at all (vault rule)
    function test_attack_sessionWithoutGuard() public {
        uint256 sid = _openSession(ENV_NOGUARD);
        uint256 minOut = guard.minimumOut(USDC, WETH, 500e6);
        EPKVault.Call[] memory c = _batch(USDC, 500e6, _usdcToWethV3(MSG_SENDER, 500e6, minOut));
        (uint256 deadline, bytes memory sig) = _sign(sid, AGENT_PK, c);
        vm.expectRevert(EPKVault.GuardRequired.selector);
        vm.prank(vm.addr(AGENT_PK));
        vault.execute(sid, c, deadline, sig, "");
    }

    // ------------------------------------------------------------------ there and back in one batch
    //
    // The vault charges the net outflow of a batch, so a trade there and back costs the daily limit only its loss.
    // Before rule set 2 a stolen key could do this on the same fork: ten batches turned over 150,000 USDC and the
    // limit was charged 1,588. In a pool of the thief's own, up to 1 % of every leg would have gone to the thief.

    // 18. trade there and back in one batch, so that the daily limit sees only the loss
    function test_attack_buysBackWhatItSold() public {
        uint256 usdc = 15_000e6;
        uint256 weth = guard.minimumOut(USDC, WETH, usdc);
        uint256 back = guard.minimumOut(WETH, USDC, weth);
        bytes memory there = _v3In(MSG_SENDER, usdc, weth, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory return_ = _v3In(MSG_SENDER, weth, back, abi.encodePacked(WETH, uint24(500), USDC), true);

        // in one router call, in two router calls, and back through another Uniswap version
        _buysBack(_bothWays(usdc, weth, _two(V3_IN, there, V3_IN, return_), ""), USDC);
        _buysBack(_bothWays(usdc, weth, _exec1(V3_IN, there), _exec1(V3_IN, return_)), USDC);
        _buysBack(_bothWays(usdc, weth, _two(V3_IN, there, V2_IN, _v2In(MSG_SENDER, weth, back, WETH, USDC)), ""), USDC);
        // starting from the other token
        _buysBack(_bothWays(usdc, weth, _two(V3_IN, return_, V3_IN, there), ""), WETH);
        // and as a loop inside one path
        bytes memory loop = abi.encodePacked(USDC, uint24(500), WETH, uint24(500), USDC);
        _buysBack(_batch(USDC, usdc, _exec1(V3_IN, _v3In(MSG_SENDER, usdc, usdc, loop, true))), USDC);
    }

    // 19. the same inside a single V4_SWAP, where only the difference would ever be paid
    function test_attack_v4BuysBackWhatItSold() public {
        uint128 usdc = 15_000e6;
        uint128 weth = uint128(guard.minimumOut(USDC, WETH, usdc));
        uint128 back = uint128(guard.minimumOut(WETH, USDC, weth));
        UniswapGuard.PoolKey memory key = _guardKey(_v4Key(address(0)));
        bytes[] memory params = new bytes[](4);
        params[0] = abi.encode(UniswapGuard.V4ExactInSingle(key, false, usdc, weth, 0, ""));
        params[1] = abi.encode(UniswapGuard.V4ExactInSingle(key, true, weth, back, 0, ""));
        params[2] = abi.encode(USDC, uint256(usdc));
        params[3] = abi.encode(WETH, uint256(0));
        bytes memory actions = abi.encodePacked(A_IN_SINGLE, A_IN_SINGLE, A_SETTLE_ALL, A_TAKE_ALL);
        _buysBack(_batch(USDC, usdc, _exec1(V4, abi.encode(actions, params))), USDC);
    }

    // 20. a route cut into steps, each just inside the 1 %: the batch as a whole would lose almost 2 %
    function test_attack_lossAddedUpOverSteps() public {
        uint256 usdc = 5_000e6;
        uint256 weth = guard.minimumOut(USDC, WETH, usdc);
        uint256 btc = guard.minimumOut(WETH, CBBTC, weth);
        bytes memory first = _v3In(MSG_SENDER, usdc, weth, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory second = _v3In(MSG_SENDER, weth, btc, abi.encodePacked(WETH, uint24(500), CBBTC), true);
        _execFails(_bothWays(usdc, weth, _two(V3_IN, first, V3_IN, second), ""), UniswapGuard.BatchLosesTooMuch.selector);
        // a large wrap in the same batch does not make the loss look smaller
        EPKVault.Call[] memory b = _bothWays(usdc, weth, _two(V3_IN, first, V3_IN, second), "");
        EPKVault.Call[] memory c = new EPKVault.Call[](b.length + 1);
        c[0] = EPKVault.Call(WETH, 10 ether, abi.encodeWithSignature("deposit()"));
        for (uint256 i = 0; i < b.length; i++) {
            c[i + 1] = b[i];
        }
        _execFails(c, UniswapGuard.BatchLosesTooMuch.selector);
    }

    /// The same two steps with honest minimums (0.4 % each) pass on the real pools.
    function test_twoSteps_withTightMinimums() public {
        uint256 usdc = 5_000e6;
        uint256 weth = guard.minimumOut(USDC, WETH, usdc) * 9_960 / 9_900;
        uint256 btc = guard.minimumOut(WETH, CBBTC, weth) * 9_960 / 9_900;
        bytes memory first = _v3In(MSG_SENDER, usdc, weth, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory second = _v3In(MSG_SENDER, weth, btc, abi.encodePacked(WETH, uint24(500), CBBTC), true);
        _exec(pid, OP_PK, _bothWays(usdc, weth, _two(V3_IN, first, V3_IN, second), ""));
        assertGe(IERC20(CBBTC).balanceOf(address(vault)), btc);
    }

    /// Wrap native coin and sell it in the same batch; `WETH` needs to be a spender only, not a payee.
    function test_wrapThenSell() public {
        uint256 weth = 2 ether;
        uint256 min = guard.minimumOut(WETH, USDC, weth);
        bytes memory sell = _v3In(MSG_SENDER, weth, min, abi.encodePacked(WETH, uint24(500), USDC), true);
        EPKVault.Call[] memory b = _batch(WETH, weth, _exec1(V3_IN, sell));
        EPKVault.Call[] memory c = new EPKVault.Call[](6);
        c[0] = EPKVault.Call(WETH, weth, abi.encodeWithSignature("deposit()"));
        for (uint256 i = 0; i < 5; i++) {
            c[i + 1] = b[i];
        }
        uint256 had = IERC20(USDC).balanceOf(address(vault));
        uint256 left = vault.availableToSpend(address(0));
        _exec(pid, OP_PK, c);
        assertGe(IERC20(USDC).balanceOf(address(vault)) - had, min);
        assertEq(IERC20(WETH).balanceOf(address(vault)), 20e18, "wrapped and sold, the rest untouched");
        assertEq(left - vault.availableToSpend(address(0)), weth, "charged as native coin");
        assertFalse(vault.isDestination(WETH));
    }

    /// One way, a trade is charged to the daily limit in full, and splitting it over two pools still works.
    function test_splitRoute_isChargedInFull() public {
        uint256 part = 5_000e6;
        uint256 min = guard.minimumOut(USDC, WETH, part);
        bytes memory v3 = _v3In(MSG_SENDER, part, min, abi.encodePacked(USDC, uint24(500), WETH), true);
        bytes memory v3b = _v3In(MSG_SENDER, part, min, abi.encodePacked(USDC, uint24(3000), WETH), true);
        uint256 left = vault.availableToSpend(USDC);
        _exec(pid, OP_PK, _batch(USDC, 2 * part, _two(V3_IN, v3, V3_IN, v3b)));
        assertEq(left - vault.availableToSpend(USDC), 2 * part, "charged in full");
    }

    /// A price feed that is clamped reports exactly its bound: that is no price.
    function test_attack_priceAtItsBound() public {
        int256[3] memory answers = [int256(100e8), int256(100_000e8), int256(99e8)];
        for (uint256 i = 0; i < answers.length; i++) {
            vm.mockCall(
                ETH_USD,
                abi.encodeWithSignature("latestRoundData()"),
                abi.encode(uint80(1), answers[i], _now(), _now(), uint80(1))
            );
            vm.expectRevert(abi.encodeWithSelector(UniswapGuard.BadPrice.selector, WETH));
            guard.price(WETH);
        }
        vm.clearMockedCalls();
        assertGt(guard.price(WETH), 0);
    }

    /// Since EPK 2.4.2 Permit2 is a spender, not a payee: the vault itself refuses to send tokens to it.
    function test_permit2IsNoPayee() public view {
        assertTrue(IEPKVaultEmergency(address(vault)).isSpender(PERMIT2));
        assertFalse(vault.isDestination(PERMIT2));
        assertEq(vault.vaultVersion(), 20_402);
        assertEq(guard.RULES(), 2);
    }
}
