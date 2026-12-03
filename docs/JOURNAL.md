# Build journal

What was built, when, and the facts that prove it. Times are Europe/Berlin.

## 2026-12-03 (Thursday) — day 1, hacking opened at 18:00

- **~20:40** Repository started. Decision: one universal repository for EPK partner modules
  (`epk-integrations`), Uniswap first. EPK core added unchanged as a submodule at tag `v2.4.0-testnet`.
- **Gap found in the existing EPK:** its DexGuard understood only classic V2 / V3 router calls and
  refused every Universal Router call — but today's Uniswap swaps, the Trading API and v4 all go
  through the Universal Router. An AI agent in an EPK vault could not use modern Uniswap safely.
- **~21:30** `UniswapGuard.sol` written: decodes Universal Router 2.1.x commands (V2, V3, V4 swaps),
  v4 actions, Permit2 approvals; prices every swap against Chainlink; v4 hook allowlist; after-batch
  balance check. Checked against the router's own source (`Dispatcher.sol`, v4 `Actions.sol`), pinned
  to the deployed release 2.1.2.
- **~22:30** 22 / 22 tests pass on a fork of **Base mainnet** (block 65,700,600) with the real
  Universal Router 2.1.2, Permit2, v2 / v3 pools, v4 PoolManager, Chainlink ETH/USD and USDC/USD:
  - V3: 1,000 USDC → **0.6233 WETH**; the guard demanded at least **0.6168** (Chainlink price − 1 %).
  - V4 (own no-hook pool on the real PoolManager): 1,000 USDC → **0.6218 WETH**.
  - **17 attacks refused** (table in the README).
  - Moment for the video: the first v4 run failed with Uniswap's own `V4TooLittleReceived` — the test
    pool was too thin, so even the router refused it. Deeper pool → passed.
- **~22:50** Live demo on Base Sepolia started: 0.04 test ETH bridged from Ethereum Sepolia to Base
  Sepolia through the official Base bridge — Sepolia tx
  `0x4347cf6ef3aaecfeb2a55a9788619fcc76e4244b1841caa337a67d177ffb80e8`.

## Numbers for slides

| | |
|---|---|
| Uniswap contracts used | Universal Router 2.1.2, Permit2, v4 PoolManager, v2 + v3 pools |
| Price source | Chainlink ETH/USD, USDC/USD |
| Commands understood | V2 / V3 / V4 swaps (exact in / out), 6 v4 actions |
| Attacks refused in tests | 17 |
| Tests | 22 / 22 on a Base mainnet fork |

## 2026-12-03 — live demo deployed on Base Sepolia (~23:00)

Deployed by the founder's testnet wallet `0xA2BD166173925E5b8E640f091b0f3bEcBbBE15f8` (22 transactions,
about 17.5 M gas, ~0.0002 test ETH). Addresses (`deployments/base-sepolia.json`):

| | Address |
|---|---|
| EPK vault (2.4.0, proxy) | `0x8B7c46020A12Dd74C5cf1D46CBF0F7978ff86F43` |
| UniswapGuard | `0x81Ac99466291D2324bf459c7345F5506D9b90158` |
| dUSD (demo dollar, priced by Chainlink USDC/USD) | `0x73a79604Bc39b1f6B57Cc68159EE3fc041Ac7Dd9` |
| Universal Router 2.1.2 (Uniswap) | `0x8702463e73f74d0b6765aBceb314Ef07aCb92650` |
| v4 PoolManager (Uniswap) | `0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408` |
| v4 pool | WETH / dUSD, fee 0.05 %, tick spacing 10, no hook, liquidity in ticks −203,510 … −201,510 |

Policy 0 of the vault: signer and agent = the founder's wallet, validator = UniswapGuard. The vault holds
1,000 dUSD. Before anything was sent, the three demo batches were signed with the founder's key and
only simulated: safe swap passes; "output to a thief" → `UnsupportedV4Action(14)`; "any price" →
`PriceTooLow(1, 1228746064774866)`.

Demo page: `demo/index.html` (run `python -m http.server 5178 --directory demo`, open in a browser with
MetaMask on Base Sepolia).

## 2026-12-03 — the three demo batches recorded on Base Sepolia (~23:15)

Signed (EIP-712) and sent from the founder's wallet `0xA2BD…E15f8`. Attacks were sent on purpose with a
fixed gas limit, so each refusal is on-chain.

| Batch | Tx | Block | Result |
|---|---|---|---|
| Safe swap: 2 dUSD → WETH, Uniswap v4 | `0x382a7b3488dbd754b7f51ac12ef8ed87b3f4738c5d3c116a50500c1d65488271` | 67,054,913 | **success**: 2 dUSD → **0.001243 WETH**; guard minimum 0.001209; gas 466,754 |
| Attack: v4 `TAKE` of the output to a thief | `0x70dd72a0fc86ee5030edcd9c1ba46201c16507805d9f150f10c290351c5dde8c` | 67,054,947 | **reverted** `UnsupportedV4Action(14)`; vault balances unchanged |
| Attack: minimum output = 1 | `0x0ae867a6528158d22c31077b49dcced903a8e62e8cb7967e1cfe21826f9c2152` | 67,054,980 | **reverted** `PriceTooLow(1, 1212007876352544)`; vault balances unchanged |

The demo page now shows these three under "Recorded on-chain", read live from the chain.
Screenshots (local, Full HD, for the video, `media/screens/`): `2026-12-03-demo-top.png`, `2026-12-03-demo-full.png`
(page with the three on-chain records), `2026-12-03-tests-22-pass.png` (22 / 22 tests), `2026-12-03-github-readme.png` (repository page), `2026-12-03-basescan-1-safe-swap-success.jpg` (BaseScan: Success, 2 dUSD vault → PoolManager, 0.00124319 WETH PoolManager → vault), `2026-12-03-basescan-2-thief-fail.jpg`, `2026-12-03-basescan-3-anyprice-fail.jpg` (BaseScan: Fail, execution reverted).
