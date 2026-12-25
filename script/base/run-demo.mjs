// The Base Sepolia demo: the founder's wallet signs each batch for the EPK vault (EIP-712) and sends it — the
// attacks too, with a fixed gas limit, so every refusal is recorded on-chain. Writes deployments/base-sepolia.runs.json.
//
//   (cd script/hedera && npm install)   # ethers comes from there
//   OWNER_PK=0x... node script/base/run-demo.mjs
import fs from "node:fs";
import { createRequire } from "node:module";
import { CFG, SCENARIOS, makeDemo } from "../../demo/app.js";

const { ethers } = createRequire(new URL("../hedera/", import.meta.url))("ethers");
const d = JSON.parse(fs.readFileSync(new URL("../../deployments/base-sepolia.json", import.meta.url)));
for (const k of ["vault", "guard", "dusd"]) {
  if (d[k].toLowerCase() !== CFG[k].toLowerCase()) throw new Error(`demo/app.js has another ${k} than deployments/base-sepolia.json`);
}
const provider = new ethers.JsonRpcProvider(CFG.rpc, CFG.chainId, { staticNetwork: true });
if (Number(await provider.send("eth_chainId", [])) !== CFG.chainId) throw new Error("not Base Sepolia");
const w = new ethers.Wallet(process.env.OWNER_PK, provider);
const demo = makeDemo(ethers);
const AMOUNT = 2_000_000n; // 2 dUSD
const runs = [];
for (const [kind, s] of Object.entries(SCENARIOS)) {
  const block = await provider.getBlock("latest");
  const minOut = await demo.quote(provider, AMOUNT);
  const calls = demo.buildCalls(kind, AMOUNT, minOut, block.timestamp);
  const deadline = BigInt(block.timestamp + 3600);
  const td = demo.typedData(w.address, calls, await demo.nonce(provider), deadline);
  const data = demo.executeData(calls, deadline, await w.signTypedData(td.domain, td.types, td.value));
  const v = await demo.simulate(provider, w.address, data);
  const verdict = v ? `${v.name}(${v.args.join(", ")})` : "allowed";
  if ((s.expect === "passes") !== (v === null) || (v && v.name !== s.expect)) throw new Error(`${kind}: ${verdict}, expected ${s.expect}`);
  const before = await demo.balances(provider);
  const tx = await w.sendTransaction({ to: CFG.vault, data, gasLimit: 1_200_000n });
  const r = await provider.waitForTransaction(tx.hash);
  if ((r.status === 1) !== (v === null)) throw new Error(`${kind}: ${verdict} before, status ${r.status} on chain (${tx.hash})`);
  await new Promise((ok) => setTimeout(ok, 3000)); // the public node may answer the balance a block late
  const after = await demo.balances(provider);
  const run = {
    vault: d.vault, kind, title: s.title, tx: tx.hash, block: r.blockNumber, status: r.status === 1 ? "success" : "reverted", verdict,
    gasUsed: r.gasUsed.toString(), dusd: ethers.formatUnits(after.dusd - before.dusd, 6), weth: ethers.formatEther(after.weth - before.weth),
    guardMinimum: ethers.formatEther(minOut),
  };
  runs.push(run);
  fs.writeFileSync(new URL("../../deployments/base-sepolia.runs.json", import.meta.url), JSON.stringify(runs, null, 2) + "\n");
  console.log(JSON.stringify(run));
}
provider.destroy();
