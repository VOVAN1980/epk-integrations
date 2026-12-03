# EPK Integrations

Open-source modules that connect an EPK vault to outside protocols, so AI agents and trading bots can
use them without being able to lose the vault's money.

EPK (Execution Policy Kernel) is a vault for AI agents: the owner sets limits, allowed targets and
guards; the agent signs actions; the vault refuses anything outside the rules. Each module here is an
immutable **guard**: it can only refuse, it never moves funds and holds no permissions.

| Module | Status | What it does |
|---|---|---|
| [Uniswap Guard](#uniswap-guard) | in progress | Safe swaps through the Uniswap Universal Router: V2, V3 and **V4** swaps, Permit2 |

Built during ETHGlobal Agentic Markets (Continuity Track). Not audited.

## What existed before and what is new

| | Before the event | New in this repository |
|---|---|---|
| EPK vault (policies, agent sessions, limits, timelock, guard hooks) | yes — [`ibiti-epk-core`](https://github.com/VOVAN1980/ibiti-epk-core), tag `v2.4.0-testnet`, used here unchanged as a git submodule | — |
| DexGuard for classic V2 / V3 `SwapRouter` calls | yes (same repository) | — |
| Universal Router command streams (V2, V3, **V4** swaps, Permit2, wrap / unwrap, sweep) | refused as unsupported | **Uniswap Guard** decodes and checks them |
| v4 hooks | — | only pools without hooks or with listed hooks |
| Permit2 approvals for a contract vault | — | checked: only to the Universal Router, capped amount, short expiry |

## Uniswap Guard

An AI agent asks Uniswap for a swap (Trading API or its own route) and gets a Universal Router call.
Before the vault runs it, the guard reads every command inside it and refuses anything that could
lose the vault's money: output sent elsewhere, a price far below the Chainlink fair price, unknown
tokens, pools with unknown v4 hooks, long deadlines, oversized trades. After the batch it checks what
really arrived.

## AI attribution

See [`AI_ATTRIBUTION.md`](AI_ATTRIBUTION.md).

## License

MIT for everything in `contracts/`, `test/`, `script/` and `demo/` of this repository. The EPK core
(submodule) keeps its own license.
