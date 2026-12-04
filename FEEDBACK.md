# Feedback for the Uniswap developer platform

From building the EPK Uniswap Guard: a rule set that reads Universal Router calls made by an AI
agent from a smart-contract vault, before they run.

## What worked well

- **Universal Router source is easy to follow.** `Dispatcher.sol` documents, next to every command,
  the exact `abi.decode` tuple it reads. That made an independent decoder (our guard) straightforward
  and checkable line by line.
- **`deploy-addresses/*.json`** in the universal-router repo: one place to find every router release
  per chain. We pinned our tests to `UniversalRouterV2_1_2` on Base from there.
- **v4 actions are a small, clear vocabulary.** `SWAP_EXACT_IN_SINGLE` + `SETTLE_ALL` + `TAKE_ALL` is
  enough for a safe swap, and the PoolManager's rule that every delta must be closed makes it possible
  to reason about where value can go.
- **Forking Base mainnet** with the real router, Permit2, PoolManager and pools worked first time with
  Foundry and the public RPC.

## What was hard

- **Input layouts change between router releases.** 2.1.x adds a per-hop price floor: `uint256[] minHopPriceX36`
  as a sixth field of the V2 / V3 swap inputs, a single `uint256 minHopPriceX36` in the v4 single-hop parameter
  structs (`IV4Router.ExactInputSingleParams`, `ExactOutputSingleParams`) and a `uint256[]` in the multi-hop ones
  (`ExactInputParams`, `ExactOutputParams`). An integrator decoding calldata (security tools, wallets, guards,
  indexers) must know the exact release. A per-release table of input layouts in the docs would help a lot.
- **A vault that checks every call.** The common examples use `PERMIT2_PERMIT` with an off-chain signature. An EPK
  vault does not sign permits: every call it makes is signed by its agent and checked by its guard, and no allowance
  may survive the batch. We used `approve(Permit2)` → `Permit2.approve(router)` → `execute` → both allowances back to
  zero. An official example for this shape — a policy-checked contract vault that must end every batch with zero
  allowances — would have saved time.
- **Recipient and amount sentinels** (`MSG_SENDER = 1`, `ADDRESS_THIS = 2`, `CONTRACT_BALANCE`,
  `OPEN_DELTA = 0`) are spread across libraries. One page listing them, with what each means for the
  payer and recipient, matters for anyone checking calls for safety.
- **v4 hooks from a safety point of view.** For an agent, "which hooks are safe to swap through" is
  the key question. A registry or published list of audited hooks per chain would let guards allow
  them by default instead of refusing every hook.

## Requests

1. A documented, versioned **calldata decoding spec** for Universal Router commands and v4 actions.
2. Guidance on which **Trading API flow** a policy-checked contract vault should use (no Permit2 signature,
   `MSG_SENDER` recipients only, allowances back to zero in the same batch), with an example response.
3. A flag in the Trading API response that says which **v4 hooks** a route touches.
