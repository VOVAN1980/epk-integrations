# Specification

The rules each guard must enforce. The code and tests follow this file; changes to the rules are made
here first. The first two guards were written during ETHGlobal Agentic Markets (December 2026).

## Uniswap Guard

### Goal

An AI agent that trades from an EPK vault must be able to use Uniswap the way Uniswap is used today —
through the Universal Router, including v4 pools — without any way to lose the vault's money, even if
the agent is fooled by a prompt injection or its key is stolen.

The vault already had DexGuard for classic V2 / V3 router calls; it refused Universal Router calls
outright. This module closes that gap.

### Rules

A batch the agent signs may contain only:

1. **Token approvals to Permit2** for listed tokens (or resets to zero). In the vault, Permit2 is on the list of
   **spenders**, not of payees: it may take an approval, it never receives a transfer.
2. **Permit2 allowances** to a configured Universal Router: listed token, at most the per-trade cap,
   expiring within the guard's maximum deadline. No other Permit2 function.
3. **Wrapping:** `deposit()` on the wrapped native token, booked on both sides. (That token is a spender in the vault,
   it need not be a payee.)
4. **Universal Router `execute(commands, inputs, deadline)`** with a deadline no longer than the maximum,
   no native coin, at most 8 commands, each one of:
   - `V2_SWAP_EXACT_IN`, `V2_SWAP_EXACT_OUT`, `V3_SWAP_EXACT_IN`, `V3_SWAP_EXACT_OUT`;
   - `V4_SWAP` with only the actions `SWAP_EXACT_IN_SINGLE`, `SWAP_EXACT_IN`, `SWAP_EXACT_OUT_SINGLE`,
     `SWAP_EXACT_OUT`, `SETTLE_ALL`, `TAKE_ALL`.
5. Plain token transfers and plain native payments (the vault checks the recipient and its limits) — never to the
   router, Permit2, the PoolManager or the wrapped native token.

Addresses are accepted only where a word starts (`inputs`, each of its elements, the V2 path, everything inside
`V4_SWAP`), so a ThreatFeedGuard next to this guard sees them. Tokens packed inside a V3 path it cannot see; this
guard's own list covers them.

Every swap:

- is paid by the vault and delivered to the vault;
- uses only listed tokens (2–4 tokens on a V2 path, up to 3 hops on V3 / V4);
- in v4, uses pools with no hook or a hook on the guard's list;
- spends no more than the token's per-trade cap;
- promises at least the Chainlink fair price minus the maximum slippage (exact input), or pays at most
  the fair price plus it (exact output); a stale, broken or out-of-bounds price refuses the swap, and so does a
  price exactly at its bound (that is what a clamped feed reports).

A batch **never buys back a token it has sold** — not in one router call, not in two, not through another
Uniswap version, not as a loop inside one path. The vault charges a batch's *net* outflow, so a trade there and
back would cost the daily limit only its loss. One way, every trade is charged in full. (The same rule as in the
core's DexGuard since release 2.4.2.) It also refuses an honest batch that sells a token and buys the same token with
another one: such trades go into two batches.

A batch **as a whole loses no more than one swap may**: what its swaps are guaranteed to bring is worth at least what
they may cost, minus the maximum slippage, at the feeds' prices. Otherwise a route cut into steps would lose the
maximum on every step, while the tokens in between cost no limit. A route of several steps therefore needs tighter
minimums, or one multi-hop swap. (Both rules: rule set 2, `UniswapGuard.RULES`, since 2026-12-25.)

After the batch, every token a swap touched must have changed by at least the guaranteed amount
(minimum outputs in, maximum inputs out). The vault's own rules still apply on top: per-asset limits,
session budgets, the lists of payees and spenders, timelock, no ERC-20 allowance left after a batch. (An allowance
inside Permit2 may last until it expires; without the ERC-20 allowance to Permit2 it is worth nothing.)

### Settings used in the tests and the demo

| Setting | Tests (fork of Base mainnet) | Demo (Base Sepolia) |
|---|---|---|
| Maximum slippage vs Chainlink | 1 % | 1 % |
| Maximum deadline (router call and Permit2 allowance) | 10 minutes | 10 minutes |
| Per-trade cap | 10 WETH, 20,000 USDC, 1 cbBTC | 0.05 WETH, 100 dUSD |
| Oldest price accepted | 1 hour (ETH), 25 hours (USDC, cbBTC) | 1 day (ETH), 2 days (USDC) |
| v4 hooks allowed | none | none |
| Router | Universal Router 2.1.2 | Universal Router 2.1.2 |

### Out of scope (refused, not inspected)

Native ETH in or out of a swap (wrap it with `deposit()` first), `PERMIT2_PERMIT` signatures (a vault contract cannot sign
them), sweeps, transfers and fee payments from the router, sub-plans, liquidity commands, other
venues. Fee-on-transfer and rebasing tokens are not supported. The `hookData` of a listed v4 hook is not read.

## Hedera Guard

### Goal

The same EPK vault on Hedera. The founder's decision (2026-12-04): bring EPK to Hedera and close what is
specific to Hedera — money that moves through the network's system contracts, not through ERC-20 calls —
and use Hedera's own services where they make the vault safer.

### Rules

A batch the agent signs may contain only:

1. **Hedera Token Service (`0x167`)**
   - `associateToken(account, token)` / `associateTokens(account, tokens)`: `account` must be the vault,
     every token listed.
   - `transferToken(token, from, to, amount)`: listed token, `from` = the vault, `amount` > 0, `to` one of
     the vault's own allowlisted destinations (read live from the vault). The vault must also track the token,
     otherwise it would leave without a limit.
   - Everything else on `0x167` is refused: `approve`, NFT approvals, `cryptoTransfer`, `transferFrom`,
     mint / burn / wipe / freeze, key and token updates.
2. **Listed HTS tokens:** `transfer` and `approve` (the vault checks recipient, spender and that the
   allowance is zero after the batch) and the HIP-719 `associate()`.
3. **Plain HBAR payments** (no calldata). The vault checks the destination and its HBAR limit; the guard adds
   a cap per batch in US cents, converted to tinybars by the Exchange Rate system contract (`0x168`) at
   validation time. HBAR attached to a contract call is refused.
4. Nothing else: the Account Service (`0x16a`), every other system address (`0x0`–`0x3e7`) and every other
   contract are refused.

**After the batch** every promised transfer of a listed token must really have left the vault. The Token Service answers
a transfer it cannot make with a code and does not revert, and the vault does not read that code. (The answer to an
association is not checked: no money depends on it.)

The guard's notes on a batch are kept per caller and vault, so a stranger who calls it writes only into notes of his
own. (Rule set 2, `HederaGuard.RULES`, since 2026-12-25.)

### Settings used in the demo

| Setting | Value |
|---|---|
| Listed token | hUSD, HTS `0.0.11728812`, 6 decimals, no admin / supply / wipe / freeze / pause key |
| HBAR cap per batch | 50 US cents |
| Vault HBAR limit | 100 HBAR per day; hUSD 10,000 per day |
| Destinations | the founder's wallet only |

### Hedera services used

Token Service (`0x167`, and the HIP-719 token facade), Account Service (`0x16a`, refused on purpose),
Exchange Rate (`0x168`), Consensus Service (agent journal topic, through the Hedera SDK).
