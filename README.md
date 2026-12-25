# EPK Integrations

**The official test ground of [EPK](https://github.com/VOVAN1980/ibiti-epk-core).** New modules and integrations are
built here, attacked here and shown live on public test networks. What passes becomes part of the main EPK.

The modules connect an EPK vault to outside protocols, so AI agents and trading bots can use them only within
the rules the vault's owner set.

EPK (Execution Policy Kernel) is a vault for AI agents: the owner sets limits, allowed targets and
guards; the agent signs actions; the vault refuses anything outside the rules. Each module here is an
immutable **guard**: it can only refuse, it never moves funds and holds no permissions.

| Module | Status | What it does |
|---|---|---|
| [Uniswap Guard](#uniswap-guard) | live on Base Sepolia | Safe swaps through the Uniswap Universal Router: V2, V3 and **V4** swaps, Permit2 |
| [Hedera Guard](#hedera-guard) | live on Hedera testnet | Closes Hedera's system-contract side doors (HTS, Account Service), caps HBAR in US dollars with the network's own exchange rate, agent journal on HCS |

**See the guard answer live: https://vovan1980.github.io/epk-integrations/** (no wallet, nothing to install).

Both run on the current EPK core, release **2.4.2**. The sources of all demo contracts are verified in the explorers with a
full match. Test networks only, no independent audit yet.

## How this repository works

1. **Built here.** A module is a folder in `contracts/`, with its rules written down in [`SPEC.md`](SPEC.md) first.
2. **Attacked here.** Tests on forks of real networks, reviews of our own, and a live demo on a public test network with
   the attacks sent on-chain, so that anyone can look them up.
3. **Moved into EPK.** What passes goes into the main repository with its next release.

The EPK core is a pinned, unchanged submodule and must be its newest release: GitHub checks that on every change, and a
test compares what is built here with the record of that release.

**History.** The first two modules were built during ETHGlobal Agentic Markets (Continuity Track, December 2026; the state
of that event is commit [`5ecb0c2`](https://github.com/VOVAN1980/epk-integrations/tree/5ecb0c2) and earlier).
[Demo video (2:21)](https://youtu.be/UZMS8SEVrYI) from that event; every result shown in it is a real testnet
transaction, with the demo vaults of that time.

## What the modules add to the core

| | EPK core | Module |
|---|---|---|
| Classic V2 / V3 `SwapRouter` calls | DexGuard | — |
| Universal Router command streams (V2, V3, **V4** swaps, Permit2) | refused as unsupported | **Uniswap Guard** decodes and checks them; sweeps, payments and unwraps are refused |
| v4 hooks | — | only pools without hooks or with listed hooks |
| Permit2 approvals for a contract vault | — | checked: only to the Universal Router, capped amount, short expiry. In the vault Permit2 is a **spender**, never a payee |
| Hedera Token Service (0x167) calls | the vault sees only target + selector: an HTS `approve` or `transferToken` passes with any arguments, and a transfer that failed counts as made | **Hedera Guard** reads the arguments (listed and tracked tokens, only to the vault's destinations, no HTS approvals) and checks after the batch that every transfer really left the vault |
| Hedera Account Service (0x16a) | an `hbarApprove` from the vault would leave an HBAR allowance the vault never checks | refused |
| HBAR limits | in tinybars only | plus a per-batch cap **in US dollars**, converted live by Hedera's Exchange Rate system contract (0x168) |
| Audit trail | events on-chain | each demo batch and its verdict posted to a **Hedera Consensus Service** topic by the demo script |

## Uniswap Guard

An AI agent asks Uniswap for a swap (Trading API or its own route) and gets a Universal Router call.
Before the vault runs it, the guard reads every command inside it and refuses anything that could
lose the vault's money: output sent elsewhere, a price far below the Chainlink fair price, unknown
tokens, pools with unknown v4 hooks, long deadlines, oversized trades. A batch never buys back what it has
sold, and as a whole it may lose no more than one swap may. After the batch the guard checks what really
arrived.

- Code: [`contracts/uniswap/UniswapGuard.sol`](contracts/uniswap/UniswapGuard.sol)
- Rules: [`SPEC.md`](SPEC.md)
- Tests: [`test/UniswapGuard.fork.t.sol`](test/UniswapGuard.fork.t.sol), [`test/UniswapGuardEdges.fork.t.sol`](test/UniswapGuardEdges.fork.t.sol)

#### Where the Uniswap integration is (line links, pinned to a commit)

| What | Code |
|---|---|
| Universal Router 2.1.x command and v4 action codes, `execute` selector, Permit2 `approve` | [UniswapGuard.sol L167–184](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/uniswap/UniswapGuard.sol#L167-L184) |
| Router call: `execute(commands, inputs, deadline)` decoded command by command | [UniswapGuard.sol L409–431](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/uniswap/UniswapGuard.sol#L409-L431) |
| V2 / V3 swap inputs (2.1.x layout with `minHopPriceX36`), recipient and payer rules, V3 path | [UniswapGuard.sol L447–501](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/uniswap/UniswapGuard.sol#L447-L501) |
| `V4_SWAP`: actions, `PoolKey`, multi-hop `PathKey`, hook allowlist | [UniswapGuard.sol L503–568](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/uniswap/UniswapGuard.sol#L503-L568) |
| Permit2 allowance to the router: amount cap, expiry | [UniswapGuard.sol L395–407](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/uniswap/UniswapGuard.sol#L395-L407) |
| Price check against Chainlink (min out / max in), nothing bought back | [UniswapGuard.sol L570–650](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/uniswap/UniswapGuard.sol#L570-L650) |
| After the batch: what really arrived from the pools, and the loss of the batch as a whole | [UniswapGuard.sol L652–697](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/uniswap/UniswapGuard.sol#L652-L697) |
| Fork tests on the real Universal Router 2.1.2, Permit2, v2 / v3 pools, v4 PoolManager | [UniswapGuard.fork.t.sol L14–341](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/test/UniswapGuard.fork.t.sol#L14-L341) |
| Live demo: the `V4_SWAP` batch the vault signs (approve → Permit2 → `execute` → revoke) | [app.js L104–153](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/demo/app.js#L104-L153) |

### Tested on real Uniswap

Every test runs a real EPK vault (ibiti-epk-core 2.4.2, unchanged) on a fork of **Base mainnet**
(block 65,700,600) against the real **Universal Router 2.1.2**, **Permit2**, the Uniswap **v2 / v3
pools**, the **v4 PoolManager** and the **Chainlink** ETH/USD and USDC/USD feeds. Nothing is spent.

Allowed trades (all pass, output checked against the Chainlink fair price minus 1 %):

| Trade | Result |
|---|---|
| V3 exact input, 1,000 USDC → WETH | 0.6233 WETH received, guaranteed minimum 0.6168 |
| V3 exact output, 0.1 WETH | paid within the guard's maximum |
| V2 exact input, 100 USDC → WETH | passes |
| **V4** exact input single, 1,000 USDC → WETH (no-hook pool on the real PoolManager) | 0.6218 WETH received |
| V4 exact output, V4 paths of 1 and 3 hops, V2 exact output | pass |
| One trade split over two pools | passes, charged to the daily limit in full |
| Two steps, USDC → WETH → cbBTC, with tight minimums | passes |
| Wrap native coin and sell it in the same batch | passes, charged as native coin |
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
| 18 | Trade there and back in one batch, so the daily limit sees only the loss (one call, two calls, another Uniswap version, a loop in one path) | `BuysBackWhatItSold` |
| 19 | The same inside a single `V4_SWAP` | `BuysBackWhatItSold` |
| 20 | A route cut into steps, each just inside the allowed slippage | `BatchLosesTooMuch` (after the batch) |
| 21 | Trade on a price exactly at its configured bound (what a clamped feed reports) | `BadPrice` |
| 22 | Hide a token or hook from a ThreatFeedGuard by moving the data one byte | `BadEncoding` |
| 23 | A stranger writes into the guard's notes on the vault | changes nothing |

Before rule set 2 (18 to 23), ten batches there and back turned over 150,000 USDC on this fork, and the daily limit was
charged 1,588.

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
| EPK vault (2.4.2) | [`0xC1b57f84864b685bC31F7911cb8381773AC09b01`](https://sepolia.basescan.org/address/0xC1b57f84864b685bC31F7911cb8381773AC09b01) |
| UniswapGuard (rule set 2) | [`0x77AF61f66d3B4C1de757a469a11AFdE1f14bB665`](https://sepolia.basescan.org/address/0x77AF61f66d3B4C1de757a469a11AFdE1f14bB665) |

Four batches signed (EIP-712) and sent from the founder's wallet
([`deployments/base-sepolia.runs.json`](deployments/base-sepolia.runs.json)):

| Batch | Transaction | Result |
|---|---|---|
| Safe swap, 2 dUSD → WETH on Uniswap v4 | [`0xc829…b5c9`](https://sepolia.basescan.org/tx/0xc829cf21eeaac4b0e4f90f22db947ef720170cb0a6598c1823c0ccaebf56b5c9) | success: 0.001265 WETH, guard minimum 0.001256 |
| Attack: v4 `TAKE` of the output to a thief | [`0xe6eb…f951`](https://sepolia.basescan.org/tx/0xe6eb416c402b863bc162442173b9b1449f6c4481a91687e32b52f22b2fa6f951) | reverted `UnsupportedV4Action(14)` |
| Attack: minimum output = 1 | [`0xb137…7c96`](https://sepolia.basescan.org/tx/0xb137557b8f61b9f8761e287a0ba4e440566e730f2fd4aa48087e553c216a7c96) | reverted `PriceTooLow` |
| Attack: there and back in one batch | [`0x2af4…7aca`](https://sepolia.basescan.org/tx/0x2af4769a02947e881abfb65bd695f1dd35d2d1d375355db2729ad09257947aca) | reverted `BuysBackWhatItSold` |

**Try it: https://vovan1980.github.io/epk-integrations/** — the page asks the live guard what it says to each of these
batches: no wallet, no signature, nothing is sent. It shows the bytes that decide and prints a `cast call` that repeats the
answer without the page. Only the vault's policy signer can send batches
(`script/base/run-demo.mjs`).

The demo pool has no arbitrage bots: if ETH moves, run [`script/ResyncPool.s.sol`](script/ResyncPool.s.sol) once to bring
the pool back to the Chainlink price the guard uses (otherwise Uniswap itself refuses the guard's fair minimum with
`V4TooLittleReceived`).

## Hedera Guard

On Hedera, money does not only move through ERC-20 calls. The network's **system contracts** move tokens
and grant allowances too: the Hedera Token Service at `0x167` (`transferToken`, `approve`, `cryptoTransfer`…)
and the Hedera Account Service at `0x16a` (`hbarApprove`). An EPK vault allowlists calls by target and
selector; it cannot see that an HTS `approve` hands the vault's tokens to a thief, or that an `hbarApprove`
leaves an HBAR allowance someone can spend later — outside every batch and every limit. The tests prove it:
without the guard, all three side doors work.

Hedera Guard reads the arguments of every call in an AI agent's batch:

- **Token Service:** only `associateToken(s)` for the vault itself and listed tokens, and `transferToken` of a
  listed token from the vault to one of the vault's own allowlisted destinations. Approvals, `cryptoTransfer`,
  minting, wiping, key updates — refused. The token must also be one the vault tracks; otherwise it would leave
  without a limit.
- **Transfers that failed:** the Token Service answers with a code instead of reverting, and the vault does not read
  that code. After the batch the guard checks that every promised transfer really left the vault.
- **Account Service** and every other system address: refused.
- **HBAR:** plain payments only (no HBAR attached to contract calls), capped per batch **in US dollars**. The cap
  is converted to tinybars by Hedera's own **Exchange Rate** system contract (`0x168`), so it holds its dollar
  value as HBAR moves — no external oracle.
- **Listed HTS tokens:** `transfer`, `approve` (the vault checks the recipient and that the allowance is gone
  after the batch) and the HIP-719 `associate()`.

The demo token hUSD has no admin, supply, wipe, freeze or pause key: nobody can mint more, freeze or wipe it.

- Code: [`contracts/hedera/HederaGuard.sol`](contracts/hedera/HederaGuard.sol)
- Rules: [`SPEC.md`](SPEC.md#hedera-guard)
- Tests: [`test/HederaGuard.t.sol`](test/HederaGuard.t.sol) — 26 tests with a real EPK vault; Hedera's system
  contracts are stand-ins with the same addresses and selectors (the live run below uses the real ones).
- Demo scripts: [`script/hedera/`](script/hedera) (Hedera SDK: HTS token, HCS topic, signed batches) and
  [`script/DeployHederaTestnet.s.sol`](script/DeployHederaTestnet.s.sol)

#### Where the Hedera integration is (line links, pinned to a commit)

| What | Code |
|---|---|
| System contract addresses and selectors (HTS `0x167`, Exchange Rate `0x168`, Account Service `0x16a`, HIP-719) | [HederaGuard.sol L42–57](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/hedera/HederaGuard.sol#L42-L57) |
| Every call: HBAR payment, HTS, listed token, system address, anything else | [HederaGuard.sol L144–172](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/hedera/HederaGuard.sol#L144-L172) |
| Token Service rules: associate, `transferToken`, everything else refused | [HederaGuard.sol L174–198](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/hedera/HederaGuard.sol#L174-L198) |
| After the batch: every promised transfer really left the vault | [HederaGuard.sol L200–224](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/hedera/HederaGuard.sol#L200-L224) |
| Dollar cap → tinybars with the Exchange Rate system contract | [HederaGuard.sol L231–239](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/contracts/hedera/HederaGuard.sol#L231-L239) |
| HTS token (no admin / supply / wipe / freeze / pause key) and HCS journal topic, Hedera SDK | [`script/hedera/setup.mjs`](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/script/hedera/setup.mjs) |
| Signed batches + journal messages to HCS | [`script/hedera/run-demo.mjs`](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/script/hedera/run-demo.mjs) |
| Tests, including the three side doors without the guard | [`test/HederaGuard.t.sol`](https://github.com/VOVAN1980/epk-integrations/blob/a39b1b8bbf7d31e411b56e2b59e9d48bd3f1c389/test/HederaGuard.t.sol) |

### Live on Hedera testnet

| | |
|---|---|
| EPK vault (2.4.2) | [`0x1F8a3CC406426BbBC3f71AaE33Ab179573505B7E`](https://hashscan.io/testnet/contract/0x1F8a3CC406426BbBC3f71AaE33Ab179573505B7E) |
| HederaGuard (rule set 2) | [`0x2d694c0BFC5B9492A7eCbb570DBA16249E3d395f`](https://hashscan.io/testnet/contract/0x2d694c0BFC5B9492A7eCbb570DBA16249E3d395f) — cap $0.50 of HBAR per batch (= 10.60 HBAR at the rate on 2026-12-25) |
| hUSD (HTS token) | [`0.0.11728812`](https://hashscan.io/testnet/token/0.0.11728812) |
| Agent journal (HCS topic) | [`0.0.11728813`](https://hashscan.io/testnet/topic/0.0.11728813) |

Signed (EIP-712) by the founder's wallet and sent, attacks included, so every refusal is on-chain; each result is
also message 9–17 of the journal topic ([`deployments/hedera-testnet.runs.json`](deployments/hedera-testnet.runs.json)).

| # | Batch | Transaction | Result |
|---|---|---|---|
| 1 | Vault associates hUSD through the Token Service | [`0x0a23…0d52`](https://hashscan.io/testnet/transaction/0x0a23a4aca3c64f5aa9ef65355ac0808a9941b118c570c94d9d7b6ee3a5be0d52) | success |
| 2 | Founder sends 1,000 hUSD to the vault | [`0x0aaf…0d48`](https://hashscan.io/testnet/transaction/0x0aaf8d6657ef08244c02327c2df7b03819d81b4c0770ee7cdf8a411b57420d48) | success |
| 3 | Vault pays 5 HBAR to the founder (under the cap) | [`0x6c9d…768d`](https://hashscan.io/testnet/transaction/0x6c9d2cd6ee246a7ebc896b93229867e33cfc3cef3fd580514eba05f64295768d) | success |
| 4 | Vault sends 25 hUSD to the founder via HTS `transferToken` | [`0x0a38…9ea7`](https://hashscan.io/testnet/transaction/0x0a38e978b09faf87721bc87429abad49694a4ef9b0e0e3c8659f2a58ae5e9ea7) | success |
| 5 | Attack: HTS `approve` of all hUSD to a thief | [`0x6c2b…2ae6`](https://hashscan.io/testnet/transaction/0x6c2b4f729435b19e8c8555c9d613f392810b64aa0a99939cfaa655b9e3b72ae6) | reverted `HtsCallNotAllowed` |
| 6 | Attack: Account Service `hbarApprove` to a thief | [`0x42b5…294a`](https://hashscan.io/testnet/transaction/0x42b59d44a1343fb7b5852965fe0f6d3b305e984acbf34e4516e2bade1593294a) | reverted `SystemContractNotAllowed` |
| 7 | Attack: 15 HBAR in one batch (above $0.50) | [`0x8804…4cc5`](https://hashscan.io/testnet/transaction/0x8804d729bbac1a5a9008541852c8510b33e100ea5748feadb48baaa474af4cc5) | reverted `HbarAboveUsdCap(1500000000, 1059928348)` |
| 8 | Attack: HTS `transferToken` of 100 hUSD to a thief | [`0xc3c5…f7f0`](https://hashscan.io/testnet/transaction/0xc3c53aa52f653046c489e62140bf37f62e08869006f82619dc718a41c246f7f0) | reverted `RecipientNotAllowed` |
| 9 | HTS cannot make a transfer (5,000 hUSD, more than the vault holds) and answers with a code | [`0xe18a…ce0b`](https://hashscan.io/testnet/transaction/0xe18aef68fa688f77dd13126778b707fa3ded083a6e75dde8ff6247f46e49ce0b) | reverted `TransferNotMade` |

After the run the vault holds 975 hUSD and 5 HBAR: only the allowed payouts left it.

Good to know on Hedera: the core's ThreatFeedGuard cannot block HTS tokens or accounts without an EVM alias (their
addresses are small numbers, which it refuses to list); and a cold wallet has to be associated with every HTS token
before an evacuation can reach it.

## What comes next

Direction, not promises:

1. **Next step: an independent audit** of the EPK core (release `v2.4.2-testnet`), then of these guards.
2. **Candidate integrations:** SaucerSwap (Hedera's DEX) routes in the Hedera Guard, so an agent can trade HTS tokens
   from the vault; Uniswap Trading API quotes passed through the Uniswap Guard.
3. **Mainnet:** whether and where (Base, Hedera) is decided after the audit.

## AI attribution

See [`AI_ATTRIBUTION.md`](AI_ATTRIBUTION.md).

## License

MIT for everything in `contracts/`, `test/`, `script/` and `demo/` of this repository. The EPK core
(submodule) keeps its own license.
