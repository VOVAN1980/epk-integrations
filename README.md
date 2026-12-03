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
| EPK vault (policies, agent sessions, limits, timelock, guard hooks) | yes вЂ” [`ibiti-epk-core`](https://github.com/VOVAN1980/ibiti-epk-core), tag `v2.4.0-testnet`, used here unchanged as a git submodule | вЂ” |
| DexGuard for classic V2 / V3 `SwapRouter` calls | yes (same repository) | вЂ” |
| Universal Router command streams (V2, V3, **V4** swaps, Permit2, wrap / unwrap, sweep) | refused as unsupported | **Uniswap Guard** decodes and checks them |
| v4 hooks | вЂ” | only pools without hooks or with listed hooks |
| Permit2 approvals for a contract vault | вЂ” | checked: only to the Universal Router, capped amount, short expiry |

## Uniswap Guard

An AI agent asks Uniswap for a swap (Trading API or its own route) and gets a Universal Router call.
Before the vault runs it, the guard reads every command inside it and refuses anything that could
lose the vault's money: output sent elsewhere, a price far below the Chainlink fair price, unknown
tokens, pools with unknown v4 hooks, long deadlines, oversized trades. After the batch it checks what
really arrived.

- Code: [`contracts/uniswap/UniswapGuard.sol`](contracts/uniswap/UniswapGuard.sol)
- Rules: [`SPEC.md`](SPEC.md)
- Tests: [`test/UniswapGuard.fork.t.sol`](test/UniswapGuard.fork.t.sol)

### Tested on real Uniswap

Every test runs a real EPK vault (ibiti-epk-core 2.4.0, unchanged) on a fork of **Base mainnet**
(block 65,700,600) against the real **Universal Router 2.1.2**, **Permit2**, the Uniswap **v2 / v3
pools**, the **v4 PoolManager** and the **Chainlink** ETH/USD and USDC/USD feeds. Nothing is spent.

Allowed trades (all pass, output checked against the Chainlink fair price minus 1 %):

| Trade | Result |
|---|---|
| V3 exact input, 1,000 USDC в†’ WETH | 0.6233 WETH received, guaranteed minimum 0.6168 |
| V3 exact output, 0.1 WETH | paid within the guard's maximum |
| V2 exact input, 100 USDC в†’ WETH | passes |
| **V4** exact input single, 1,000 USDC в†’ WETH (no-hook pool on the real PoolManager) | 0.6218 WETH received |
| AI-agent session key, inside the owner's envelope | passes |

Attacks (all refused):

| # | Attack signed by a fooled agent or a stolen key | Refused with |
|---|---|---|
| 1 | Swap output sent to the attacker | `RecipientNotVault` |
| 2 | Minimum output = 1 (sandwich bait) | `PriceTooLow` |
| 3 | Overpay on an exact-output swap | `PriceTooHigh` |
| 4 | Route through a worthless token | `TokenNotAllowed` |
| 5 | v4 pool with an unknown hook | `HookNotAllowed` |
| 6 | v4 `TAKE` of the output to the attacker | `UnsupportedV4Action` |
| 7 | `SWEEP` / `TRANSFER` out of the router | `UnsupportedCommand` |
| 8 | Commands hidden in a sub-plan | `UnsupportedCommand` |
| 9 | Swap flagged "allowed to fail" | `AllowRevertNotAllowed` |
| 10 | Spend the router's balance instead of the vault's | `PayerNotVault` |
| 11 | Permit2 allowance to the attacker | `Permit2ToNonRouter` |
| 12 | Permit2 allowance that lasts a year | `BadDeadline` |
| 13 | Far deadline, or `execute` without a deadline | `BadDeadline` / `UnsupportedCall` |
| 14 | One oversized trade | `AmountTooLarge` |
| 15 | Trade on a stale price | `StalePrice` |
| 16 | Swap, then move the output out in the same batch | `BalanceCheckFailed` (after the batch) |
| 17 | AI-agent session without a guard calls the router | `GuardRequired` (vault) |

Run them:

```bash
git clone --recursive https://github.com/VOVAN1980/epk-integrations && cd epk-integrations
forge test -vv
# optional: BASE_RPC_URL=<archive RPC> FORK_BLOCK=<block>
```

### Live on Base Sepolia

A real EPK vault guarded by UniswapGuard, trading on the real Universal Router 2.1.2 and v4
PoolManager (pool WETH / dUSD, no hook; dUSD is a demo dollar priced by Chainlink USDC/USD).
Addresses: [`deployments/base-sepolia.json`](deployments/base-sepolia.json).

| | Address |
|---|---|
| EPK vault | [`0x8B7c46020A12Dd74C5cf1D46CBF0F7978ff86F43`](https://sepolia.basescan.org/address/0x8B7c46020A12Dd74C5cf1D46CBF0F7978ff86F43) |
| UniswapGuard | [`0x81Ac99466291D2324bf459c7345F5506D9b90158`](https://sepolia.basescan.org/address/0x81Ac99466291D2324bf459c7345F5506D9b90158) |

Three batches signed (EIP-712) and sent from the founder's wallet:

| Batch | Transaction | Result |
|---|---|---|
| Safe swap, 2 dUSD в†’ WETH on Uniswap v4 | [`0x382aвЂ¦8271`](https://sepolia.basescan.org/tx/0x382a7b3488dbd754b7f51ac12ef8ed87b3f4738c5d3c116a50500c1d65488271) | success: 0.001243 WETH, guard minimum 0.001209 |
| Attack: v4 `TAKE` of the output to a thief | [`0x70ddвЂ¦8c`](https://sepolia.basescan.org/tx/0x70dd72a0fc86ee5030edcd9c1ba46201c16507805d9f150f10c290351c5dde8c) | reverted `UnsupportedV4Action(14)` |
| Attack: minimum output = 1 | [`0x0ae8вЂ¦52`](https://sepolia.basescan.org/tx/0x0ae867a6528158d22c31077b49dcced903a8e62e8cb7967e1cfe21826f9c2152) | reverted `PriceTooLow` |

Try it yourself: `python -m http.server 5178 --directory demo`, open http://localhost:5178 with MetaMask.
Only the vault's policy signer can send batches; anyone can read the three recorded results.

## AI attribution

See [`AI_ATTRIBUTION.md`](AI_ATTRIBUTION.md).

## License

MIT for everything in `contracts/`, `test/`, `script/` and `demo/` of this repository. The EPK core
(submodule) keeps its own license.
