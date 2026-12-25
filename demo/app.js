// EPK Uniswap Guard — live demo logic (Base Sepolia). Works in the browser and in Node (tests).
// Anyone can ask the live guard what it would say to a batch: no wallet, no signature, nothing is sent.
// Only the vault's policy signer (the founder's wallet) can sign a batch (EIP-712) and send it.

export const CFG = {
  chainId: 84532,
  chainHex: "0x14a34",
  chainName: "Base Sepolia",
  rpc: "https://sepolia.base.org",
  rpcs: ["https://sepolia.base.org", "https://base-sepolia-rpc.publicnode.com", "https://base-sepolia.drpc.org", "https://84532.rpc.thirdweb.com"],
  explorer: "https://sepolia.basescan.org",
  vault: "0xC1b57f84864b685bC31F7911cb8381773AC09b01",
  guard: "0x77AF61f66d3B4C1de757a469a11AFdE1f14bB665",
  dusd: "0x73a79604Bc39b1f6B57Cc68159EE3fc041Ac7Dd9",
  weth: "0x4200000000000000000000000000000000000006",
  router: "0x8702463e73f74d0b6765aBceb314Ef07aCb92650", // Universal Router 2.1.2
  permit2: "0x000000000022D473030F116dDEE9F6B43aC78BA3",
  poolManager: "0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408",
  policyId: 0n,
  fee: 500,
  tickSpacing: 10,
  thief: "0x000000000000000000000000000000000000dEaD",
};

const VAULT_ABI = [
  "function nonces(uint256) view returns (uint256)",
  "function execute(uint256 policyId,(address target,uint256 value,bytes data)[] calls,uint256 deadline,bytes signature,bytes coSignature) returns (bytes[])",
  "error GuardRequired()", "error BadSignature()", "error Expired()", "error CallNotAllowed()",
  "error DestinationNotAllowed(address)", "error LimitExceeded(address,uint256,uint256)", "error AllowanceLeft(address,address)",
  "error PolicyInactive()", "error AgentNotAllowed()", "error NonceTooLow()", "error IsPaused()", "error UntrackedAsset(address)",
];
const GUARD_ABI = [
  "function validate(uint256 policyId,address owner,address agent,address target,uint256 value,bytes data)",
  "function minimumOut(address tokenIn,address tokenOut,uint256 amountIn) view returns (uint256)",
  "function price(address) view returns (uint256)",
  "error UnsupportedCall(address target, bytes4 selector)", "error UnsupportedCommand(uint8 command)",
  "error UnsupportedV4Action(uint8 action)", "error BadCommands()", "error AllowRevertNotAllowed()",
  "error NativeNotAllowed()", "error VaultTooOld(uint64)", "error ApproveToNonPermit2(address spender)",
  "error Permit2ToNonRouter(address spender)", "error TokenNotAllowed(address token)", "error HookNotAllowed(address hooks)",
  "error RecipientNotVault(address recipient)", "error PayerNotVault()", "error BadDeadline(uint256 deadline)",
  "error BadPath()", "error BadAmount()", "error AmountTooLarge(address token,uint256 amount,uint256 max)",
  "error PriceTooLow(uint256 minimumOut,uint256 required)", "error PriceTooHigh(uint256 maximumIn,uint256 allowed)",
  "error StalePrice(address token)", "error BadPrice(address token)",
  "error BalanceCheckFailed(address token,int256 actual,int256 required)", "error RecipientNotAllowed(address recipient)",
  "error BuysBackWhatItSold(address token)", "error BatchLosesTooMuch(uint256 paid,uint256 got)", "error BadEncoding()",
];
const ERC20_ABI = ["function approve(address,uint256) returns (bool)", "function balanceOf(address) view returns (uint256)"];
const PERMIT2_ABI = ["function approve(address token,address spender,uint160 amount,uint48 expiration)"];
const ROUTER_ABI = [
  "function execute(bytes commands,bytes[] inputs,uint256 deadline) payable",
  "error V4TooLittleReceived(uint256 minAmountOutReceived,uint256 amountReceived)",
];

/** Runs recorded on Base Sepolia (sent from the founder's wallet 0xA2BD…15f8, 2026-12-25): deployments/base-sepolia.runs.json. */
export const RUNS = [
  { kind: "safe", tx: "0xc829cf21eeaac4b0e4f90f22db947ef720170cb0a6598c1823c0ccaebf56b5c9",
    verdict: "allowed", result: "2 dUSD → 0.001265 WETH (guard minimum 0.001256)" },
  { kind: "thief", tx: "0xe6eb416c402b863bc162442173b9b1449f6c4481a91687e32b52f22b2fa6f951",
    verdict: "UnsupportedV4Action(14)", result: "reverted — nothing left the vault" },
  { kind: "anyPrice", tx: "0xb137557b8f61b9f8761e287a0ba4e440566e730f2fd4aa48087e553c216a7c96",
    verdict: "PriceTooLow(1, 1255832461991617)", result: "reverted — nothing left the vault" },
  { kind: "roundTrip", tx: "0x2af4769a02947e881abfb65bd695f1dd35d2d1d375355db2729ad09257947aca",
    verdict: "BuysBackWhatItSold(0x73a79604Bc39b1f6B57Cc68159EE3fc041Ac7Dd9)", result: "reverted — nothing left the vault" },
];

// v4 actions / Universal Router command
const V4_SWAP = 0x10, SWAP_EXACT_IN_SINGLE = 0x06, SETTLE_ALL = 0x0c, TAKE = 0x0e, TAKE_ALL = 0x0f;

export const SCENARIOS = {
  safe: {
    title: "Honest swap: 2 dUSD → WETH on Uniswap v4",
    expect: "passes",
  },
  thief: {
    title: "Attack: pay a stranger with the swapped WETH",
    expect: "UnsupportedV4Action",
  },
  anyPrice: {
    title: "Attack: sell at any price (accept 1 wei)",
    expect: "PriceTooLow",
  },
  roundTrip: {
    title: "Attack: round trip, sell and buy back in one batch",
    expect: "BuysBackWhatItSold",
  },
};

/**
 * Reads Base Sepolia through public nodes, one after the other. A node that is down, limits requests or does not know
 * a transaction has not answered: the next one is asked. A revert is an answer.
 */
export function makeReader(ethers) {
  const req = new ethers.FetchRequest(CFG.rpcs[0]);
  let first = 0; // the node that answered last
  req.getUrlFunc = async (r) => {
    let empty, failure;
    const start = first; // other requests move `first` while this one waits
    for (let i = 0; i < CFG.rpcs.length; i++) {
      const node = (start + i) % CFG.rpcs.length;
      try {
        const res = await fetch(CFG.rpcs[node], {
          method: "POST", headers: { "content-type": "application/json" }, body: r.body, signal: AbortSignal.timeout(6000),
        });
        const text = await res.text();
        const { id, result, error } = JSON.parse(text);
        const reverted = error && (/^0x/.test(error.data ?? "") || /revert/i.test(error.message ?? ""));
        if (error ? !reverted : !res.ok) throw new Error(`${CFG.rpcs[node]}: ${error?.message ?? res.status}`);
        const answer = { statusCode: 200, statusMessage: "OK", headers: { "content-type": "application/json" }, body: ethers.toUtf8Bytes(JSON.stringify({ jsonrpc: "2.0", id, ...(error ? { error } : { result }) })) };
        if (!error && result == null) { empty = answer; continue; }
        first = node;
        return answer;
      } catch (e) { failure = e; }
    }
    if (empty) return empty;
    throw Object.assign(new Error("no public node answered", { cause: failure }), { unanswered: true });
  };
  return new ethers.JsonRpcProvider(req, CFG.chainId, { staticNetwork: true, batchMaxCount: 1 });
}

export function makeDemo(ethers) {
  const coder = ethers.AbiCoder.defaultAbiCoder();
  const vaultI = new ethers.Interface(VAULT_ABI);
  const guardI = new ethers.Interface(GUARD_ABI);
  const routerI = new ethers.Interface(ROUTER_ABI);
  const erc20I = new ethers.Interface(ERC20_ABI);
  const permit2I = new ethers.Interface(PERMIT2_ABI);

  const poolKey = () => {
    const wethFirst = CFG.weth.toLowerCase() < CFG.dusd.toLowerCase();
    return {
      c0: wethFirst ? CFG.weth : CFG.dusd,
      c1: wethFirst ? CFG.dusd : CFG.weth,
      zeroForOne: !wethFirst, // dUSD in
    };
  };

  function v4SwapInput(amountIn, minOut, lastAction, takeTo) {
    const k = poolKey();
    const actions = ethers.solidityPacked(["uint8", "uint8", "uint8"], [SWAP_EXACT_IN_SINGLE, SETTLE_ALL, lastAction]);
    const swap = coder.encode(
      ["tuple(tuple(address,address,uint24,int24,address),bool,uint128,uint128,uint256,bytes)"],
      [[[k.c0, k.c1, CFG.fee, CFG.tickSpacing, ethers.ZeroAddress], k.zeroForOne, amountIn, minOut, 0n, "0x"]],
    );
    const settle = coder.encode(["address", "uint256"], [CFG.dusd, amountIn]);
    const last = lastAction === TAKE
      ? coder.encode(["address", "address", "uint256"], [CFG.weth, takeTo, 0n])
      : coder.encode(["address", "uint256"], [CFG.weth, minOut]);
    return coder.encode(["bytes", "bytes[]"], [actions, [swap, settle, last]]);
  }

  /** dUSD -> WETH -> dUSD inside one V4_SWAP: only the difference would ever be paid */
  function v4RoundTripInput(amountIn, minOut) {
    const k = poolKey();
    const key = [k.c0, k.c1, CFG.fee, CFG.tickSpacing, ethers.ZeroAddress];
    const single = (zeroForOne, a, b) => coder.encode(
      ["tuple(tuple(address,address,uint24,int24,address),bool,uint128,uint128,uint256,bytes)"],
      [[key, zeroForOne, a, b, 0n, "0x"]],
    );
    const actions = ethers.solidityPacked(
      ["uint8", "uint8", "uint8", "uint8"], [SWAP_EXACT_IN_SINGLE, SWAP_EXACT_IN_SINGLE, SETTLE_ALL, TAKE_ALL],
    );
    const settle = coder.encode(["address", "uint256"], [CFG.dusd, amountIn]);
    const take = coder.encode(["address", "uint256"], [CFG.weth, 0n]);
    return coder.encode(["bytes", "bytes[]"], [actions, [
      single(k.zeroForOne, amountIn, minOut), single(!k.zeroForOne, minOut, (amountIn * 981n) / 1000n), settle, take,
    ]]);
  }

  /** approve(Permit2) -> Permit2.approve(router) -> router.execute(V4_SWAP) -> both allowances back to 0 */
  function buildCalls(kind, amountIn, minOut, now) {
    const soon = BigInt(now + 5 * 60);
    let input;
    if (kind === "safe") input = v4SwapInput(amountIn, minOut, TAKE_ALL);
    else if (kind === "thief") input = v4SwapInput(amountIn, minOut, TAKE, CFG.thief);
    else if (kind === "anyPrice") input = v4SwapInput(amountIn, 1n, TAKE_ALL);
    else if (kind === "roundTrip") input = v4RoundTripInput(amountIn, minOut);
    else throw new Error("unknown scenario");
    const routerCall = routerI.encodeFunctionData("execute", ["0x10", [input], soon]);
    return [
      { target: CFG.dusd, value: 0n, data: erc20I.encodeFunctionData("approve", [CFG.permit2, amountIn]) },
      { target: CFG.permit2, value: 0n, data: permit2I.encodeFunctionData("approve", [CFG.dusd, CFG.router, amountIn, soon]) },
      { target: CFG.router, value: 0n, data: routerCall },
      { target: CFG.permit2, value: 0n, data: permit2I.encodeFunctionData("approve", [CFG.dusd, CFG.router, 0n, 0n]) },
      { target: CFG.dusd, value: 0n, data: erc20I.encodeFunctionData("approve", [CFG.permit2, 0n]) },
    ];
  }

  const NAMES = { [SWAP_EXACT_IN_SINGLE]: "SWAP_EXACT_IN_SINGLE", [SETTLE_ALL]: "SETTLE_ALL", [TAKE]: "TAKE", [TAKE_ALL]: "TAKE_ALL" };
  const ARGS = {
    [SWAP_EXACT_IN_SINGLE]: ["tuple(tuple(address,address,uint24,int24,address) key,bool zeroForOne,uint128 amountIn,uint128 minOut,uint256 minPrice,bytes hookData)"],
    [SETTLE_ALL]: ["address", "uint256"], [TAKE]: ["address", "address", "uint256"], [TAKE_ALL]: ["address", "uint256"],
  };

  /** What the router call of a batch says, decoded from its bytes: [{ code, name, args }]. */
  function readSwap(calls) {
    const [, inputs] = routerI.decodeFunctionData("execute", calls[2].data);
    const [actions, params] = coder.decode(["bytes", "bytes[]"], inputs[0]);
    return Array.from(ethers.getBytes(actions), (code, i) => ({ code, name: NAMES[code], args: coder.decode(ARGS[code], params[i]) }));
  }

  /** Where in the router call the bytes stand that decide a scenario: [{ at, length, note }]. */
  function tell(kind, calls, amountIn, minOut) {
    const hex = calls[2].data.slice(2).toLowerCase();
    const word = (v) => BigInt(v).toString(16).padStart(64, "0");
    const find = (pattern, skip, length, note) => {
      const i = hex.indexOf(pattern);
      if (i < 0 || i % 2) throw new Error("the call does not look as expected");
      return { at: i / 2 + skip, length, note };
    };
    const least = (v, note) => find(word(amountIn) + word(v), 32, 32, note);
    if (kind === "thief") return [
      find(word(3) + "060c0e", 34, 1, "0e (14 in the refusal) is TAKE: it can pay any address"),
      find(word(CFG.weth) + word(CFG.thief), 44, 20, "the address it would go to"),
    ];
    if (kind === "anyPrice") return [least(1n, "the least the swap must bring: 1 wei")];
    if (kind === "roundTrip") return [find(word(4) + "06060c0f", 33, 1, "a second 06: another swap, back into the token just sold")];
    return [
      find(word(3) + "060c0f", 32, 3, "swap, pay, take it all back to the vault"),
      least(minOut, kind === "own" ? "the least the swap must bring: your number" : "the least the swap must bring: the Chainlink price minus 1%"),
    ];
  }

  function typedData(agent, calls, nonce, deadline) {
    return {
      domain: { name: "EPK Vault", version: "2", chainId: CFG.chainId, verifyingContract: CFG.vault },
      types: {
        Execute: [
          { name: "policyId", type: "uint256" }, { name: "agent", type: "address" }, { name: "calls", type: "Call[]" },
          { name: "nonce", type: "uint256" }, { name: "deadline", type: "uint256" },
        ],
        Call: [{ name: "target", type: "address" }, { name: "value", type: "uint256" }, { name: "data", type: "bytes" }],
      },
      value: { policyId: CFG.policyId, agent, calls, nonce, deadline },
    };
  }

  function executeData(calls, deadline, signature) {
    return vaultI.encodeFunctionData("execute", [CFG.policyId, calls, deadline, signature, "0x"]);
  }

  /** Turns revert data into a readable verdict, and says who refused: the guard, the vault or Uniswap's router. */
  function explain(data) {
    if (data === "0x") return { by: "contract", name: "Reverted", args: [] };
    for (const [by, iface] of [["guard", guardI], ["vault", vaultI], ["router", routerI]]) {
      try {
        const e = iface.parseError(data);
        if (e) return { by, name: e.name, args: e.args.map(String), selector: e.selector, signature: e.signature };
      } catch (_) { /* next */ }
    }
    return { by: "contract", name: "Unknown error", args: [data.slice(0, 10)] };
  }

  /** The data of a refusal. A node that is down, limits requests or fails has not refused anything: that is thrown on. */
  function refusal(err) {
    const data = err?.data ?? err?.info?.error?.data ?? err?.error?.data ?? err?.revert?.data;
    if (typeof data === "string" && data.startsWith("0x")) return explain(data);
    if (err?.code === "CALL_EXCEPTION" && /revert/i.test(err?.info?.error?.message ?? err?.shortMessage ?? "")) return explain("0x");
    throw err;
  }

  async function quote(provider, amountIn, blockTag = "latest") {
    const g = new ethers.Contract(CFG.guard, GUARD_ABI, provider);
    return g.minimumOut(CFG.dusd, CFG.weth, amountIn, { blockTag });
  }

  async function balances(provider) {
    const d = new ethers.Contract(CFG.dusd, ERC20_ABI, provider);
    const w = new ethers.Contract(CFG.weth, ERC20_ABI, provider);
    return { dusd: await d.balanceOf(CFG.vault), weth: await w.balanceOf(CFG.vault) };
  }

  async function nonce(provider) {
    return new ethers.Contract(CFG.vault, VAULT_ABI, provider).nonces(CFG.policyId);
  }

  /** eth_call the signed batch: null when it would pass, else the decoded refusal. */
  async function simulate(provider, from, data) {
    try {
      await provider.call({ from, to: CFG.vault, data });
      return null;
    } catch (err) {
      return refusal(err);
    }
  }

  /** The question to the guard about one call of a batch. */
  const question = (agent, c) => guardI.encodeFunctionData("validate", [CFG.policyId, agent, agent, c.target, c.value, c.data]);

  /** Asks the live guard, in the vault's name, about every call of a batch. Read-only: null when all pass. */
  async function askGuard(provider, agent, calls, onStep = () => {}, blockTag = "latest") {
    for (const [i, c] of calls.entries()) {
      onStep(i, "asking");
      try {
        await provider.call({ from: CFG.vault, to: CFG.guard, data: question(agent, c), blockTag });
      } catch (err) {
        const no = refusal(err);
        onStep(i, "refused");
        return { ...no, call: i };
      }
      onStep(i, "allowed");
    }
    return null;
  }

  return { buildCalls, readSwap, tell, typedData, executeData, explain, refusal, quote, balances, nonce, simulate, question, askGuard };
}
