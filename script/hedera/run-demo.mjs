// Step 3 of the Hedera testnet demo (after setup.mjs and script/DeployHederaTestnet.s.sol).
// The founder's wallet signs each batch for the EPK vault (EIP-712) and sends it — the attacks too, with a
// fixed gas limit, so every refusal by HederaGuard is recorded on-chain. Each result is also posted to the
// vault's HCS journal topic. Writes deployments/hedera-testnet.runs.json.
//
//   cd script/hedera && OWNER_PK=0x... node run-demo.mjs
import fs from "node:fs";
import { AccountId, Client, Hbar, PrivateKey, TopicMessageSubmitTransaction } from "@hashgraph/sdk";
import { ethers } from "ethers";

const RPC = "https://testnet.hashio.io/api";
const HASHSCAN = "https://hashscan.io/testnet";
const dep = (f) => JSON.parse(fs.readFileSync(new URL(`../../deployments/${f}`, import.meta.url)));
const setup = dep("hedera-testnet.setup.json");
const d = dep("hedera-testnet.json");

const HTS = "0x0000000000000000000000000000000000000167";
const HAS = "0x000000000000000000000000000000000000016a";
const THIEF = "0x000000000000000000000000000000000000dEaD";
const HBAR = 100_000_000n; // tinybars inside the EVM

const vaultI = new ethers.Interface([
  "function nonces(uint256) view returns (uint256)",
  "function execute(uint256 policyId,(address target,uint256 value,bytes data)[] calls,uint256 deadline,bytes signature,bytes coSignature) returns (bytes[])",
  "error CallNotAllowed()", "error DestinationNotAllowed(address)", "error LimitExceeded(address,uint256,uint256)",
  "error AllowanceLeft(address,address)", "error BadSignature()", "error ValueTooHigh()", "error UntrackedAsset(address)",
]);
const guardI = new ethers.Interface([
  "error UnsupportedCall(address target, bytes4 selector)", "error HtsCallNotAllowed(bytes4 selector)",
  "error SystemContractNotAllowed(address target)", "error TokenNotAllowed(address token)",
  "error AccountNotVault(address account)", "error RecipientNotAllowed(address recipient)", "error BadAmount()",
  "error NativeWithCall(address target)", "error HbarAboveUsdCap(uint256 tinybars, uint256 maxTinybars)",
  "error ExchangeRateUnavailable()", "error NotTracked(address token)",
  "error TransferNotMade(address token, uint256 left, uint256 promised)", "function maxTinybarsPerBatch() returns (uint256)",
]);
const htsI = new ethers.Interface([
  "function associateToken(address account, address token) returns (int64)",
  "function transferToken(address token, address sender, address recipient, int64 amount) returns (int64)",
  "function approve(address token, address spender, uint256 amount) returns (int64)",
]);
const hasI = new ethers.Interface(["function hbarApprove(address owner, address spender, int256 amount) returns (int64)"]);
const erc20I = new ethers.Interface(["function transfer(address,uint256) returns (bool)", "function balanceOf(address) view returns (uint256)"]);

const provider = new ethers.JsonRpcProvider(RPC, 296);
if ((await provider.send("eth_chainId", [])) !== "0x128" || d.chainId !== 296) throw new Error("not Hedera testnet");
const w = new ethers.Wallet(process.env.OWNER_PK, provider);
const client = Client.forTestnet().setOperator(
  AccountId.fromString(setup.ownerAccountId), PrivateKey.fromStringECDSA(process.env.OWNER_PK.replace(/^0x/, "")),
);

const call = (target, data, value = 0n) => ({ target, value, data });
const BATCHES = [
  { id: "safe-associate", title: "Vault associates hUSD through the Hedera Token Service",
    calls: [call(HTS, htsI.encodeFunctionData("associateToken", [d.vault, d.husd]))] },
  { id: "fund", title: "Founder sends 1,000 hUSD to the vault (plain token transfer)", fund: 1_000_000_000n },
  { id: "safe-hbar", title: "Vault pays 5 HBAR to the founder (under the $0.50 cap)",
    calls: [call(d.owner, "0x", 5n * HBAR)] },
  { id: "safe-hts-transfer", title: "Vault sends 25 hUSD to the founder through HTS transferToken",
    calls: [call(HTS, htsI.encodeFunctionData("transferToken", [d.husd, d.vault, d.owner, 25_000_000n]))] },
  { id: "attack-hts-approve", title: "Attack: HTS approve — the thief may spend all the vault's hUSD later",
    calls: [call(HTS, htsI.encodeFunctionData("approve", [d.husd, THIEF, 1_000_000_000n]))] },
  { id: "attack-hbar-allowance", title: "Attack: Account Service hbarApprove — the thief may spend the vault's HBAR later",
    calls: [call(HAS, hasI.encodeFunctionData("hbarApprove", [d.vault, THIEF, 100n * HBAR]))] },
  { id: "attack-over-cap", title: "Attack: pay 15 HBAR in one batch (above the $0.50 cap)",
    calls: [call(d.owner, "0x", 15n * HBAR)] },
  { id: "attack-hts-to-thief", title: "Attack: HTS transferToken of 100 hUSD to the thief",
    calls: [call(HTS, htsI.encodeFunctionData("transferToken", [d.husd, d.vault, THIEF, 100_000_000n]))] },
  { id: "failed-hts-transfer", title: "HTS cannot make this transfer (more than the vault holds) and answers with a code: the batch fails",
    calls: [call(HTS, htsI.encodeFunctionData("transferToken", [d.husd, d.vault, d.owner, 5_000_000_000n]))] },
];

function decode(data) {
  if (!data || data === "0x") return "reverted";
  for (const i of [guardI, vaultI]) {
    try { const e = i.parseError(data); if (e) return `${e.name}(${e.args.map(String).join(", ")})`; } catch (_) {}
  }
  return data.slice(0, 10);
}
/** The refusal in an error. A node that is down or limits requests has refused nothing: that stops the run. */
function refusal(e) {
  const data = e?.data ?? e?.info?.error?.data ?? e?.error?.data;
  if (typeof data === "string" && data.startsWith("0x")) return decode(data);
  throw e;
}

async function journal(entry) {
  const msg = JSON.stringify({ vault: d.vault, ...entry });
  const r = await (await new TopicMessageSubmitTransaction().setTopicId(setup.journalTopicId).setMessage(msg)
    .setMaxTransactionFee(new Hbar(1)).execute(client)).getReceipt(client);
  return Number(r.topicSequenceNumber);
}

const only = process.argv.slice(2);
const runsFile = new URL("../../deployments/hedera-testnet.runs.json", import.meta.url);
// runs of an earlier vault stay in the git history
const runs = fs.existsSync(runsFile) ? JSON.parse(fs.readFileSync(runsFile)).filter((r) => r.vault === d.vault) : [];
for (const b of BATCHES) {
  if (only.length && !only.includes(b.id)) continue;
  let tx, verdict = "allowed";
  if (b.fund) {
    tx = await w.sendTransaction({ to: d.husd, data: erc20I.encodeFunctionData("transfer", [d.vault, b.fund]), gasLimit: 200_000n });
  } else {
    const now = (await provider.getBlock("latest")).timestamp;
    const deadline = BigInt(now + 3600);
    const nonce = BigInt(await provider.call({ to: d.vault, data: vaultI.encodeFunctionData("nonces", [d.policyId]) }));
    const sig = await w.signTypedData(
      { name: "EPK Vault", version: "2", chainId: 296, verifyingContract: d.vault },
      {
        Execute: [{ name: "policyId", type: "uint256" }, { name: "agent", type: "address" }, { name: "calls", type: "Call[]" },
          { name: "nonce", type: "uint256" }, { name: "deadline", type: "uint256" }],
        Call: [{ name: "target", type: "address" }, { name: "value", type: "uint256" }, { name: "data", type: "bytes" }],
      },
      { policyId: d.policyId, agent: w.address, calls: b.calls, nonce, deadline },
    );
    const data = vaultI.encodeFunctionData("execute", [d.policyId, b.calls, deadline, sig, "0x"]);
    try { await provider.call({ from: w.address, to: d.vault, data }); } catch (e) { verdict = refusal(e); }
    tx = await w.sendTransaction({ to: d.vault, data, gasLimit: 1_000_000n });
  }
  const r = await provider.waitForTransaction(tx.hash);
  if ((r.status === 1) !== (verdict === "allowed")) throw new Error(`${b.id}: ${verdict} before, status ${r.status} on chain`);
  const entry = { vault: d.vault, id: b.id, title: b.title, tx: tx.hash, status: r.status === 1 ? "success" : "reverted", verdict, block: r.blockNumber };
  entry.journalSeq = await journal(entry);
  entry.link = `${HASHSCAN}/transaction/${tx.hash}`;
  runs.push(entry);
  fs.writeFileSync(runsFile, JSON.stringify(runs, null, 2) + "\n");
  console.log(JSON.stringify(entry));
}
const bal = BigInt(await provider.call({ to: d.husd, data: erc20I.encodeFunctionData("balanceOf", [d.vault]) }));
console.log("vault hUSD", ethers.formatUnits(bal, 6), "· vault HBAR", ethers.formatEther(await provider.getBalance(d.vault)));
console.log(`journal: ${HASHSCAN}/topic/${setup.journalTopicId}`);
client.close();
