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

## 2026-12-04 (Friday) — day 2: Hedera

- **00:43** ETHGlobal (Kartik) answered: each partner chose which prizes are open to Continuity; a prize not
  marked Continuity is for new projects only. Re-read of the prize page (~13:40): two Continuity prizes —
  Uniswap ($2,000) and Hedera "Built on Hedera" ($1,000, open to projects built for a previous hackathon).
  EPK was built for earlier hackathons → founder's decision: add Hedera.
- **Gap found:** on Hedera, money also moves through system contracts. The vault allowlists target + selector,
  so an allowed HTS `approve` / `transferToken` or Account Service `hbarApprove` passes with any arguments —
  an allowance to a thief survives the batch. Proven by 3 tests "without the guard".
- **~13:45** `HederaGuard.sol` + 20 tests (real EPK vault, stand-ins for 0x167 / 0x168 / 0x16a): 20 / 20 pass.
- **~13:55** Testnet HBAR: the anonymous faucet gives 10 HBAR; the founder created a Hedera portal profile and
  sent 100 HBAR to his wallet `0xA2BD…E15f8`.
- **~14:20** Live on Hedera testnet (chain 296), all from the founder's wallet (account `0.0.11728694`):
  - hUSD created with the Hedera SDK: HTS token `0.0.11728812`, no admin / supply / wipe / freeze / pause key
    (cost ≈ 21 HBAR, the network's $1 token-creation fee).
  - Agent journal: HCS topic `0.0.11728813` (only the founder's key can post).
  - Vault `0xfCe38e5117257Df1a24dFF7bC93553b3Cc60c977` (EPK 2.4.0 unchanged — first EPK deploy on Hedera) and
    HederaGuard `0x73a79604Bc39b1f6B57Cc68159EE3fc041Ac7Dd9`: 19 transactions, 9.57 M gas.
  - The guard read the real Exchange Rate system contract: $0.50 = **10.38 HBAR** (1,038,342,528 tinybars).
- **~14:30** Eight transactions, every result also posted to the journal (messages 1–8):

| # | Batch | Tx | Result |
|---|---|---|---|
| 1 | associate hUSD via HTS | `0xea8c7a0e610f35a3702b0683e161af4bfe9feafba638504ca92aaa89d0f9567a` | success |
| 2 | founder sends 1,000 hUSD to the vault | `0x4b95b6dcc7f5b02d9ece768815d1ee8abcde587b7ca0c1c11b576c4778edf67e` | success |
| 3 | pay 5 HBAR to the founder | `0x09a63a705e36a2cc4fe84fb72465c34c6b43f2538e73ad0ac6f6fa9e8e570e69` | success |
| 4 | 25 hUSD to the founder via HTS `transferToken` | `0x05cfd201e5363e7a01e85d400a4e1338d62d2b85b5630c3f8c06e609849e5fe9` | success |
| 5 | attack: HTS `approve` to a thief | `0x86d40ecf1f3ea74b747e028cf971a4d24075e0d0d524c4c956e5cd92cd11f305` | reverted `HtsCallNotAllowed(0xe1f21c67)` |
| 6 | attack: `hbarApprove` to a thief | `0x47dcf990a619e4cd1380a3c85b4d425971465957f737a9db4d797f7a225e4a44` | reverted `SystemContractNotAllowed(0x16a)` |
| 7 | attack: 15 HBAR in one batch | `0x124d63e4dba99bdb7b28b6b8dfea684def42e1b19bcc2140ea5be16151776bb5` | reverted `HbarAboveUsdCap(1500000000, 1038342528)` |
| 8 | attack: 100 hUSD to a thief via HTS | `0x3c7ef9952a53d87b3e5b24e5e6b368784b37720462740f81b4f4fff339c83cba` | reverted `RecipientNotAllowed(0x…dEaD)` |

  After the run: vault 975 hUSD, 5 HBAR. Testnet HBAR spent in total ≈ 50 (of 110).

| Numbers for slides (Hedera) | |
|---|---|
| Hedera services used | Token Service, Account Service (blocked), Exchange Rate, Consensus Service |
| Side doors closed | HTS approve, HTS transfer to anyone, HBAR allowance, HBAR above a dollar cap, unlisted associations |
| Tests | 20 / 20 (+ 22 / 22 Uniswap) |
| On-chain | 8 transactions, 4 attacks refused, 8 journal messages |

## 2026-12-04 — Uniswap demo pool back to the market price (~15:30)

Before the video: ETH had fallen since the deploy, the Base Sepolia demo pool (no arbitrage bots) still had the old
price, so the safe swap was refused by Uniswap itself (`V4TooLittleReceived(1244375820597990, 1237067902579574)`) —
the guard asked for the fair Chainlink minimum, the stale pool could not pay it. `script/ResyncPool.s.sol` played the
arbitrage bot once from the founder's wallet: sqrtPrice 3,180,928,304,396,911,500,794,340 → 3,157,585,576,562,301,860,048,240
(the Chainlink target), last tx `0xb12cb0de3cbaad9ca343a09dcbc78c603090d5e5dfc94bcafab9b4e372c1da6d`. After it: safe swap passes (minimum 0.001247 WETH for 2 dUSD), "thief" →
`UnsupportedV4Action(14)`, "any price" → `PriceTooLow`.

## 2026-12-04 — Demo video final (evening)

- 2:20, 1920×1080, 30 fps, 23 scenes; every on-chain claim is followed by the real BaseScan / HashScan page.
- Narration: a human voice read from the script (no text-to-speech), recorded and edited in Premiere Pro by the
  founder's family. The recording came without pauses; it was split into the 23 phrases by aligning speech-recognition
  word timings (faster-whisper, local) with the script and snapping to the editor's own splice points. Every cut phrase
  was transcribed again to check that no word was cut.
- Time-stretching the voice was tried and dropped (it sounds like an echo); the pace comes from short breaths at the
  splice points and scene lengths instead. Loudness -16 LUFS, music ducked under the voice.
- Scene changes after review: narration line 21 now says "We record the demo results in a public Hedera journal.";
  the funding transaction in the Hedera results table is marked SETUP (three safe vault actions, four refused attacks).
- Published on YouTube (IBITI Labs channel): https://youtu.be/UZMS8SEVrYI — thumbnail, English and Russian subtitles
  (.srt timed to the voice), description with all contract links.

## 2026-12-04 — Uniswap hackathon feedback form sent (20:34)

The Uniswap prize requires the developer feedback form: sent from the founder's ETHGlobal account e-mail, with a
link to FEEDBACK.md. Answers: project completed, agent that executes onchain actions, Uniswap integrated, first
integration in 1-4 hours, docs 4/5, support 4/5, support used: technical docs and code examples.

## 2026-12-25 — core 2.4.2, rule set 2, new live demos

The repository is the official test ground of EPK from now on, so it has to match the release it tests.

- **Core** moved from 2.4.1 to release `v2.4.2-testnet`, compiled with the settings of the release (solc 0.8.24, shanghai);
  `test/CoreRelease.t.sol` compares the sizes with the release record.
- **Found in Uniswap Guard before the move:** the mistake DexGuard had until 2.4.2. Ten batches there and back turned over
  150,000 USDC on the Base fork, and the daily limit was charged 1,588.25.
- **Two reviews of our own** then attacked the update. Nobody could take money from a vault. Found and fixed, each with a
  test: any stranger could block a vault's HBAR payments through Hedera Guard; a failed Token Service transfer counted
  as paid; an untracked token could leave through the Token Service without a limit; a route cut into steps lost the
  allowed slippage on every step; data moved by one byte hid a token from ThreatFeed; the registries of the old demo
  vaults belonged to nobody; the first version of the GitHub check could have hidden a failed test.
- **Tests:** 70 of 70 (26 Hedera Guard, 43 Uniswap Guard on the fork, 1 core release).
- **Base Sepolia:** vault `0xC1b57f84864b685bC31F7911cb8381773AC09b01`, guard `0x77AF61f66d3B4C1de757a469a11AFdE1f14bB665`;
  the pool moved to the Chainlink price first. Four batches on chain: one swap, three attacks refused.
- **Hedera testnet:** vault `0x1F8a3CC406426BbBC3f71AaE33Ab179573505B7E`, guard `0x2d694c0BFC5B9492A7eCbb570DBA16249E3d395f`
  (about 28 test HBAR for the deployment). The funding and three batches passed, five were refused; the last one with the real Token Service
  answering that it cannot make the transfer: `TransferNotMade(hUSD, 0, 5000000000)`. Journal messages 9–17.
- **Demo page** (GitHub Pages): a 3D scene driven by the answers of the live guard, no wallet. All answers to one pick belong
  to one block, so the printed `cast call` repeats them later. Drawing the scene takes about 6 ms a frame on an integrated
  graphics chip (Radeon Vega 8) at 1009 × 768; on a slow machine it gives up sharpness and glow by itself.
- **Three reviews of our own of the page:** its words against the contracts, its code, and a first-time visitor's look. Corrected:
  the policy's key signs and a listed agent sends; the daily limit is counted last, on what really left the vault; a pick on the
  page only asks the guard. Repaired: one more animation loop after every visit to another tab, answers that waited for a
  scene scrolled out of view, requests that jumped over the only node that worked. Added: a visitor can try own numbers.
- **Sources** of the twelve demo contracts verified with a full match: BaseScan and Sourcify (HashScan and Blockscout read it there).

The same evening the public demo page was taken down: it showed the work for a contest that is over. The page belongs to the
contest that is running and is made for its judges; the demo stays in `demo/` and runs locally.
