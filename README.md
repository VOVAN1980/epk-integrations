# EPK Uniswap Guard

Safe Uniswap swaps for AI agents and trading bots that hold funds in an EPK vault.

An AI agent asks Uniswap for a swap (Trading API or its own route) and gets a Universal Router
call. Before the vault runs it, **UniswapGuard** reads every command inside it — V2, V3 and V4
swaps, Permit2 approvals, wraps and sweeps — and refuses anything that could lose the vault's money:
output sent elsewhere, a price far below the Chainlink fair price, unknown tokens, pools with
unknown v4 hooks, long deadlines, oversized trades. After the batch it checks what really arrived.

Status: built during ETHGlobal Agentic Markets (Continuity Track). Not audited.

## What existed before and what is new

| | Before the event | New in this repository |
|---|---|---|
| EPK vault (policies, agent sessions, limits, timelock, guard hooks) | yes — [`ibiti-epk-core`](https://github.com/VOVAN1980/ibiti-epk-core), tag `v2.4.0-testnet`, used here unchanged as a git submodule | — |
| DexGuard for classic V2 / V3 `SwapRouter` calls | yes (same repository) | — |
| Universal Router command streams (V2, V3, **V4** swaps, Permit2, wrap / unwrap, sweep) | refused as unsupported | **UniswapGuard** decodes and checks them |
| v4 hooks | — | only pools without hooks or with listed hooks |
| Permit2 approvals for a contract vault | — | checked: only to the Universal Router, capped amount, short expiry |

The new code is under the MIT license. The EPK core keeps its own license.

## License

MIT for everything in `contracts/`, `test/`, `script/` and `demo/` of this repository.
