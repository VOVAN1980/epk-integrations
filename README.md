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

Both run on the current EPK core, release **2.4.2**. Test networks only, no independent audit yet.
**Demo video (2:21):** [https://youtu.be/UZMS8SEVrYI](https://youtu.be/UZMS8SEVrYI) — every result shown is a real testnet transaction.

**Before this event:** EPK was built for an earlier hackathon — BNB Chain × DoraHacks OpenClaw (2026),
[DoraHacks BUIDL 39567](https://dorahacks.io/buidl/39567/), [demo video](https://www.youtube.com/watch?v=R7NdbxcQ70o) —
and runs on BNB Smart Chain testnet and opBNB testnet ([`ibiti-epk-core`](https://github.com/VOVAN1980/ibiti-epk-core)). **During this event:** everything in this
repository, from the first commit (2026-12-03 20:37 Berlin, after hacking opened) — see the
[commit history](https://github.com/VOVAN1980/epk-integrations/commits/main). The EPK core is a pinned,
unchanged submodule.

## What existed before and what is new

| | Before the event | New in this repository |
|---|---|---|
| EPK vault (policies, agent sessions, limits, timelock, guard hooks) | yes — [`ibiti-epk-core`](https://github.com/VOVAN1980/ibiti-epk-core), tag `v2.4.1-testnet`, used here unchanged as a git submodule (the live demo vaults below were created during the event, on the release before it) | — |
| DexGuard for classic V2 / V3 `SwapRouter` calls | yes (same repository) | — |
| Universal Router command streams (V2, V3, **V4** swaps, Permit2, wrap / unwrap, sweep) | refused as unsupported | **Uniswap Guard** decodes and checks them |
| v4 hooks | — | only pools without hooks or with listed hooks |
| Permit2 approvals for a contract vault | — | checked: only to the Universal Router, capped amount, short expiry |
| EPK on Hedera | never deployed on Hedera | vault deployed unchanged on Hedera testnet, guarded by the new **Hedera Guard** |
| Hedera Token Service (0x167) calls | the vault sees only target + selector: an HTS `approve` or `transferToken` passes with any arguments | **Hedera Guard** reads the arguments: association with listed tokens only, transfers only to the vault's destinations, HTS approvals refused |
| Hedera Account Service (0x16a) | an `hbarApprove` from the vault would leave an HBAR allowance the vault never checks | refused |
| HBAR limits | in tinybars only | plus a per-batch cap **in US dollars**, converted live by Hedera's Exchange Rate system contract (0x168) |
| Audit trail | events on-chain | each demo batch and its verdict posted to a **Hedera Consensus Service** topic by the demo script |

## Uniswap Guard

An AI agent asks Uniswap for a swap (Trading API or its own route) and gets a Universal Router call.
Before the vault runs it, the guard reads every command inside it and refuses anything that could
lose the vault's money: output sent elsewhere, a price far below the Chainlink fair price, unknown
tokens, pools with unknown v4 hooks, long deadlines, oversized trades. After the batch it checks what
really arrived.

- Code: [`contracts/uniswap/UniswapGuard.sol`](contracts/uniswap/UniswapGuard.sol)
- Rules: [`SPEC.md`](SPEC.md)
- Tests: [`test/UniswapGuard.fork.t.sol`](test/UniswapGuard.fork.t.sol)

#### Where the Uniswap integration is (line links, pinned to a commit)

| What | Code |
|---|---|
| Universal Router 2.1.x command and v4 action codes, `execute` selector, Permit2 `approve` | [`UniswapGuard.sol` L134–174](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/uniswap/UniswapGuard.sol#L134-L174) |
| Router call: `execute(commands, inputs, deadline)` decoded command by command | [`_checkRouterCall` L373–394](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/uniswap/UniswapGuard.sol#L373-L394) |
| V2 / V3 swap inputs (2.1.x layout with `minHopPriceX36`), recipient and payer rules, V3 path | [L396–449](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/uniswap/UniswapGuard.sol#L396-L449) |
| `V4_SWAP`: actions, `PoolKey`, multi-hop `PathKey`, hook allowlist | [`_checkV4` … `_requireHook` L450–511](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/uniswap/UniswapGuard.sol#L450-L511) |
| Permit2 allowance to the router: amount cap, expiry | [`_checkPermit2Call` L359–371](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/uniswap/UniswapGuard.sol#L359-L371) |
| Price check against Chainlink (min out / max in) | [L512–581](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/uniswap/UniswapGuard.sol#L512-L581) |
| After the batch: what really arrived from the pools | [`_afterBatch` L588–617](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/uniswap/UniswapGuard.sol#L588-L617) |
| Fork tests on the real Universal Router 2.1.2, Permit2, v2 / v3 pools, v4 PoolManager | [`UniswapGuard.fork.t.sol` L291–491](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/test/UniswapGuard.fork.t.sol#L291-L491) |
| Live demo: the `V4_SWAP` batch the vault signs (approve → Permit2 → `execute` → revoke) | [`demo/app.js` L95–125](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/demo/app.js#L95-L125) |

### Tested on real Uniswap

Every test runs a real EPK vault (ibiti-epk-core 2.4.1, unchanged) on a fork of **Base mainnet**
(block 65,700,600) against the real **Universal Router 2.1.2**, **Permit2**, the Uniswap **v2 / v3
pools**, the **v4 PoolManager** and the **Chainlink** ETH/USD and USDC/USD feeds. Nothing is spent.

Allowed trades (all pass, output checked against the Chainlink fair price minus 1 %):

| Trade | Result |
|---|---|
| V3 exact input, 1,000 USDC → WETH | 0.6233 WETH received, guaranteed minimum 0.6168 |
| V3 exact output, 0.1 WETH | paid within the guard's maximum |
| V2 exact input, 100 USDC → WETH | passes |
| **V4** exact input single, 1,000 USDC → WETH (no-hook pool on the real PoolManager) | 0.6218 WETH received |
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
| Safe swap, 2 dUSD → WETH on Uniswap v4 | [`0x382a…8271`](https://sepolia.basescan.org/tx/0x382a7b3488dbd754b7f51ac12ef8ed87b3f4738c5d3c116a50500c1d65488271) | success: 0.001243 WETH, guard minimum 0.001209 |
| Attack: v4 `TAKE` of the output to a thief | [`0x70dd…de8c`](https://sepolia.basescan.org/tx/0x70dd72a0fc86ee5030edcd9c1ba46201c16507805d9f150f10c290351c5dde8c) | reverted `UnsupportedV4Action(14)` |
| Attack: minimum output = 1 | [`0x0ae8…2152`](https://sepolia.basescan.org/tx/0x0ae867a6528158d22c31077b49dcced903a8e62e8cb7967e1cfe21826f9c2152) | reverted `PriceTooLow` |

Try it yourself: `python -m http.server 5178 --directory demo`, open http://localhost:5178 with MetaMask.
Only the vault's policy signer can send batches; anyone can read the three recorded results.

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
  minting, wiping, key updates — refused.
- **Account Service** and every other system address: refused.
- **HBAR:** plain payments only (no HBAR attached to contract calls), capped per batch **in US dollars**. The cap
  is converted to tinybars by Hedera's own **Exchange Rate** system contract (`0x168`), so it holds its dollar
  value as HBAR moves — no external oracle.
- **Listed HTS tokens:** `transfer`, `approve` (the vault checks the recipient and that the allowance is gone
  after the batch) and the HIP-719 `associate()`.

The demo token hUSD has no admin, supply, wipe, freeze or pause key: nobody can mint more, freeze or wipe it.

- Code: [`contracts/hedera/HederaGuard.sol`](contracts/hedera/HederaGuard.sol)
- Rules: [`SPEC.md`](SPEC.md#hedera-guard)
- Tests: [`test/HederaGuard.t.sol`](test/HederaGuard.t.sol) — 20 tests with a real EPK vault; Hedera's system
  contracts are stand-ins with the same addresses and selectors (the live run below uses the real ones).
- Demo scripts: [`script/hedera/`](script/hedera) (Hedera SDK: HTS token, HCS topic, signed batches) and
  [`script/DeployHederaTestnet.s.sol`](script/DeployHederaTestnet.s.sol)

#### Where the Hedera integration is (line links, pinned to a commit)

| What | Code |
|---|---|
| System contract addresses and selectors (HTS `0x167`, Exchange Rate `0x168`, Account Service `0x16a`, HIP-719) | [`HederaGuard.sol` L27–43](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/hedera/HederaGuard.sol#L27-L43) |
| Every call: HBAR payment, HTS, listed token, system address, anything else | [`_validate` L110–133](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/hedera/HederaGuard.sol#L110-L133) |
| Token Service rules: associate, `transferToken`, everything else refused | [`_checkHts` L135–156](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/hedera/HederaGuard.sol#L135-L156) |
| Dollar cap → tinybars with the Exchange Rate system contract | [`_maxTinybars` L163–171](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/contracts/hedera/HederaGuard.sol#L163-L171) |
| HTS token (no admin / supply / wipe / freeze / pause key) and HCS journal topic, Hedera SDK | [`script/hedera/setup.mjs`](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/script/hedera/setup.mjs) |
| Signed batches + journal messages to HCS | [`script/hedera/run-demo.mjs`](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/script/hedera/run-demo.mjs) |
| Tests, including the three side doors without the guard | [`test/HederaGuard.t.sol`](https://github.com/VOVAN1980/epk-integrations/blob/e61e86a4f86eee15d59710dd54ccdf41e539cb06/test/HederaGuard.t.sol) |

### Live on Hedera testnet

| | |
|---|---|
| EPK vault | [`0xfCe38e5117257Df1a24dFF7bC93553b3Cc60c977`](https://hashscan.io/testnet/contract/0xfCe38e5117257Df1a24dFF7bC93553b3Cc60c977) |
| HederaGuard | [`0x73a79604Bc39b1f6B57Cc68159EE3fc041Ac7Dd9`](https://hashscan.io/testnet/contract/0x73a79604Bc39b1f6B57Cc68159EE3fc041Ac7Dd9) — cap $0.50 of HBAR per batch (= 10.38 HBAR at the rate on 2026-12-04) |
| hUSD (HTS token) | [`0.0.11728812`](https://hashscan.io/testnet/token/0.0.11728812) |
| Agent journal (HCS topic) | [`0.0.11728813`](https://hashscan.io/testnet/topic/0.0.11728813) |

Signed (EIP-712) by the founder's wallet and sent, attacks included, so every refusal is on-chain; each result is
also message 1–8 of the journal topic.

| # | Batch | Transaction | Result |
|---|---|---|---|
| 1 | Vault associates hUSD through the Token Service | [`0xea8c…567a`](https://hashscan.io/testnet/transaction/0xea8c7a0e610f35a3702b0683e161af4bfe9feafba638504ca92aaa89d0f9567a) | success |
| 2 | Founder sends 1,000 hUSD to the vault | [`0x4b95…f67e`](https://hashscan.io/testnet/transaction/0x4b95b6dcc7f5b02d9ece768815d1ee8abcde587b7ca0c1c11b576c4778edf67e) | success |
| 3 | Vault pays 5 HBAR to the founder (under the cap) | [`0x09a6…0e69`](https://hashscan.io/testnet/transaction/0x09a63a705e36a2cc4fe84fb72465c34c6b43f2538e73ad0ac6f6fa9e8e570e69) | success |
| 4 | Vault sends 25 hUSD to the founder via HTS `transferToken` | [`0x05cf…5fe9`](https://hashscan.io/testnet/transaction/0x05cfd201e5363e7a01e85d400a4e1338d62d2b85b5630c3f8c06e609849e5fe9) | success |
| 5 | Attack: HTS `approve` of all hUSD to a thief | [`0x86d4…f305`](https://hashscan.io/testnet/transaction/0x86d40ecf1f3ea74b747e028cf971a4d24075e0d0d524c4c956e5cd92cd11f305) | reverted `HtsCallNotAllowed` |
| 6 | Attack: Account Service `hbarApprove` to a thief | [`0x47dc…4a44`](https://hashscan.io/testnet/transaction/0x47dcf990a619e4cd1380a3c85b4d425971465957f737a9db4d797f7a225e4a44) | reverted `SystemContractNotAllowed` |
| 7 | Attack: 15 HBAR in one batch (above $0.50) | [`0x124d…6bb5`](https://hashscan.io/testnet/transaction/0x124d63e4dba99bdb7b28b6b8dfea684def42e1b19bcc2140ea5be16151776bb5) | reverted `HbarAboveUsdCap(1500000000, 1038342528)` |
| 8 | Attack: HTS `transferToken` of 100 hUSD to a thief | [`0x3c7e…3cba`](https://hashscan.io/testnet/transaction/0x3c7ef9952a53d87b3e5b24e5e6b368784b37720462740f81b4f4fff339c83cba) | reverted `RecipientNotAllowed` |

After the run the vault holds 975 hUSD and 5 HBAR: only the allowed payouts left it.

## What comes next

Direction, not promises:

1. **Next step: an independent audit** of the EPK core (release `v2.4.1-testnet`) and of these guards.
2. **Candidate integrations:** SaucerSwap (Hedera's DEX) routes in the Hedera Guard, so an agent can trade HTS tokens
   from the vault; Uniswap Trading API quotes passed through the Uniswap Guard.
3. **Mainnet:** whether and where (Base, Hedera) is decided after the audit.

## AI attribution

See [`AI_ATTRIBUTION.md`](AI_ATTRIBUTION.md).

## License

MIT for everything in `contracts/`, `test/`, `script/` and `demo/` of this repository. The EPK core
(submodule) keeps its own license.
