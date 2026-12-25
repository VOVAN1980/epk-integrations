// The page around the scene. Every answer shown here comes from a public node of the network, asked at that moment.
import { CFG, RUNS, SCENARIOS, makeDemo, makeReader } from "./app.js";

const E = window.ethers;
if (!E) {
  document.querySelector("#reply .lead").textContent = "The page could not load its library from cdnjs.cloudflare.com. Please allow that address and reload.";
  throw new Error("ethers did not load");
}
const demo = makeDemo(E);
const read = makeReader(E);
const AMOUNT = 2_000_000n; // 2 dUSD
const OWNER = "0xA2BD166173925E5b8E640f091b0f3bEcBbBE15f8"; // the vault's policy signer and agent
const calm = matchMedia("(prefers-reduced-motion: reduce)").matches;

const $ = (id) => document.getElementById(id);
const all = (q, root = document) => [...root.querySelectorAll(q)];
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
const short = (a) => a.slice(0, 6) + "…" + a.slice(-4);
const usd = (v) => Number(E.formatUnits(v, 6)).toLocaleString("en", { maximumFractionDigits: 2 });
const eth = (v) => Number(E.formatEther(v)).toFixed(6);
const why = (e) => (e.shortMessage || e.message || String(e)).slice(0, 200);
const scan = (h, kind = "tx") => `${CFG.explorer}/${kind}/${h}`;
/** Text goes in as text, never as HTML: part of it comes from nodes. */
function h(tag, attrs = {}, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
  el.append(...kids.filter((k) => k != null));
  return el;
}
const out = (href, text, cls = "") => h("a", { href, target: "_blank", rel: "noopener", class: cls }, text);

const PLAIN = {
  UnsupportedV4Action: "Inside a swap only SWAP, SETTLE_ALL and TAKE_ALL are allowed, so the output can only go back to the vault.",
  PriceTooLow: "The least this swap must bring is below the Chainlink price minus 1 %.",
  BuysBackWhatItSold: "A batch never buys back what it has sold. One way only: every trade counts against the daily limit in full.",
  StalePrice: "The price feed of this test network is older than the guard accepts. Without a fresh price it refuses every trade.",
  BadPrice: "The price feed of this test network gives no usable price. Without one the guard refuses every trade.",
};

// ------------------------------------------------------------------ what the visitor sees while the guard reads

const say = $("say");
/** Letters settle out of random hex. */
async function settle(el, text) {
  if (!calm) for (let i = 0; i <= text.length; i += 0.5) {
    el.textContent = text.slice(0, i) + Array.from(text.slice(Math.floor(i)), (c) => (c === " " ? " " : "0123456789ABCDEF"[Math.floor(Math.random() * 16)])).join("");
    await pause(24);
  }
  el.textContent = text;
}
function answer(cls, big, small, ...more) {
  const title = h("h2", { class: "word" }, big);
  say.className = "say " + cls;
  $("reply").replaceChildren(title, h("p", { class: "lead" }, small), ...more.filter(Boolean));
  $("spoken").textContent = `${big}. ${small}`; // for screen readers: only the finished words
  return settle(title, big);
}
const steps = all("#batch li");
function step(i, state) {
  steps[i].className = state;
  steps[i].querySelector("i").textContent = { asking: "asking", allowed: "allowed", refused: "refused", skipped: "not read" }[state] ?? "";
}

// ------------------------------------------------------------------ the bytes

function showBytes(kind, calls, minOut) {
  const hex = calls[2].data.slice(2), marks = demo.tell(kind, calls, AMOUNT, minOut);
  const grid = $("hex");
  const rows = [];
  for (let at = 0, size = 4; at < hex.length / 2; at += size, size = 32) {
    const line = h("span", { class: "w" });
    let run = "", cls = null, half = null; // two halves of 16 bytes: side by side, or one under the other on a phone
    const flush = () => { if (run) half.append(h("span", { class: cls }, run)); run = ""; };
    for (let b = at; b < Math.min(at + size, hex.length / 2); b++) {
      if ((b - at) % 16 === 0) { flush(); cls = null; half = h("span", { class: "half" }); line.append(half); }
      const byte = hex.slice(b * 2, b * 2 + 2), mark = marks.findIndex((m) => b >= m.at && b < m.at + m.length);
      const next = mark >= 0 ? "hit" : byte === "00" ? "zero" : "";
      if (next !== cls) { flush(); cls = next; }
      run += byte;
    }
    flush();
    const row = h("div", { class: "r" }, h("span", { class: "o" }, at.toString(16).padStart(4, "0")), line);
    marks.filter((m) => m.at >= at && m.at < at + size).forEach((m) => row.append(h("span", { class: "note" }, m.note)));
    rows.push(row);
  }
  grid.replaceChildren(...rows);
  const tree = demo.readSwap(calls).map(({ code, name, args }) => {
    const text = {
      SWAP_EXACT_IN_SINGLE: () => {
        const [s] = args, sell = s.zeroForOne === (CFG.dusd.toLowerCase() === s.key[0].toLowerCase());
        return sell ? `${usd(s.amountIn)} dUSD for WETH, at least ${s.minOut < 10n ** 9n ? s.minOut + " wei" : eth(s.minOut)}`
          : `${eth(s.amountIn)} WETH back into dUSD, at least ${usd(s.minOut)}`;
      },
      SETTLE_ALL: () => `pay dUSD into the pool, ${usd(args[1])} at most`,
      TAKE: () => `all the WETH to ${short(args[1])}, a stranger`,
      TAKE_ALL: () => "all the WETH back to the vault",
    }[name]();
    return h("li", {}, h("code", {}, code.toString(16).padStart(2, "0")), h("b", {}, name), h("span", {}, text));
  });
  $("tree").replaceChildren(...tree);
  const last = tree.at(-1), swaps = tree.filter((li) => li.querySelector("b").textContent.startsWith("SWAP"));
  const guilty = { thief: last, anyPrice: swaps[0], roundTrip: swaps[1] }[kind];
  guilty?.classList.add("bad");
  $("bytes").dataset.kind = kind;
  $("bytesOf").textContent = `batch ${Object.keys(SCENARIOS).indexOf(kind) + 1}, “${document.querySelector(`.shot[data-kind=${kind}] b`).textContent}”`;
  $("command").textContent = `cast call ${CFG.guard} --from ${CFG.vault} --rpc-url ${CFG.rpc} --data ${demo.question(OWNER, calls[2])}`;
  const first = grid.querySelector(".hit")?.closest(".r");
  if (first) grid.scrollTo({ top: first.offsetTop - grid.clientHeight / 2 + 20, behavior: calm ? "auto" : "smooth" });
}

// ------------------------------------------------------------------ asking

let scene = null, busy = false, chosen = null;

async function ask(kind) {
  if (busy) return;
  busy = true;
  chosen = kind;
  document.body.classList.add("busy");
  all(".shot").forEach((b) => b.classList.toggle("on", b.dataset.kind === kind));
  steps.forEach((_, i) => step(i, ""));
  $("batch").dataset.kind = kind;
  $("swapName").textContent = { safe: "", thief: ", pay a stranger", anyPrice: " at any price", roundTrip: " there and back" }[kind];
  answer("wait", "READING", "The guard on Base Sepolia reads the batch, call by call.");
  const flight = scene?.shoot(kind === "safe" ? "honest" : "attack") ?? Promise.resolve();
  let reached = -1;
  try {
    const block = await read.getBlock("latest");
    let no = null, calls = null, minOut = 0n;
    try { minOut = await demo.quote(read, AMOUNT); } catch (e) { no = demo.refusal(e); } // no fresh price: it refuses every trade
    const began = performance.now();
    if (!no) {
      calls = demo.buildCalls(kind, AMOUNT, minOut, block.timestamp);
      showBytes(kind, calls, minOut);
      no = await demo.askGuard(read, OWNER, calls, (i, state) => { reached = i; step(i, state); scene?.step(i, state); });
    }
    const took = Math.round(performance.now() - began);
    await flight;
    await pause(calm ? 0 : 500);
    steps.forEach((_, i) => { if (i > reached) step(i, "skipped"); });
    const proof = h("p", { class: "proof" }, "Answer of ", out(scan(CFG.guard, "address"), short(CFG.guard)),
      ` at block ${block.number.toLocaleString("en")}`, calls ? `, ${reached + 1} ${reached ? "calls" : "call"} read in ${(took / 1000).toFixed(1)} s` : "");
    if (no) {
      scene?.refuse();
      await answer("no", "REFUSED", PLAIN[no.name] ?? "The guard does not allow this call.", h("p", { class: "error" }, `${no.name}(${no.args.map((a) => (/^0x.{40}$/.test(a) ? short(a) : a)).join(", ")})`), proof);
    } else if (SCENARIOS[kind].expect !== "passes") {
      scene?.giveUp();
      await answer("alarm", "NOT REFUSED", "This must not happen. Please tell us what you see here.", proof);
    } else {
      await scene?.allow();
      await answer("ok", "ALLOWED", `2 dUSD may become at least ${eth(minOut)} WETH, and it goes back into the vault.`, proof);
    }
  } catch (e) {
    scene?.giveUp();
    steps.forEach((_, i) => step(i, ""));
    answer("alarm", "NO ANSWER", "None of the public test nodes answered. Please try again in a moment.", h("p", { class: "proof" }, why(e)));
  }
  document.body.classList.remove("busy");
  busy = false;
}

all(".shot").forEach((b) => b.addEventListener("click", () => ask(b.dataset.kind)));
document.addEventListener("keydown", (e) => {
  if (e.ctrlKey || e.metaKey || e.altKey) return;
  const b = all(".shot")[Number(e.key) - 1];
  if (b) ask(b.dataset.kind);
});
$("all").addEventListener("click", async () => {
  for (const b of all(".shot")) { await ask(b.dataset.kind); await pause(calm ? 0 : 1500); }
});
$("copy").addEventListener("click", async () => {
  await navigator.clipboard.writeText($("command").textContent);
  $("copy").textContent = "Copied";
  setTimeout(() => { $("copy").textContent = "Copy"; }, 1600);
});

// ------------------------------------------------------------------ live numbers

async function refresh() {
  const b = await demo.balances(read);
  $("holds").textContent = `${usd(b.dusd)} dUSD · ${eth(b.weth)} WETH`;
}
async function heartbeat() {
  if (document.hidden) return;
  const n = await read.getBlockNumber().catch(() => null);
  document.body.classList.toggle("offline", n === null);
  $("block").textContent = n === null ? "no node answers" : n.toLocaleString("en");
}
heartbeat();
setInterval(heartbeat, 10_000);
refresh().catch(() => {});

// ------------------------------------------------------------------ the record: what was sent for real

function row({ ok, title, verdict, block, href, tx }) {
  const link = out(href, "", "row " + (ok === null ? "unknown" : ok ? "pass" : "fail"));
  link.append(
    h("span", { class: "state" }, ok === null ? "no answer" : ok ? "passed" : "reverted"),
    h("span", { class: "what" }, title, h("small", {}, verdict)),
    h("span", { class: "at" }, block ? Number(block).toLocaleString("en") : ""),
    h("span", { class: "tx" }, short(tx)));
  return link;
}
const count = { base: [], hedera: [] };
function tally() {
  const rows = [...count.base, ...count.hedera];
  if (rows.length < 13 || rows.includes(null)) return; // not everything is read: the numbers of the record stay
  $("sent").textContent = rows.length;
  $("passed").textContent = rows.filter((ok) => ok).length;
  $("reverted").textContent = rows.filter((ok) => ok === false).length;
}
async function baseRecord() {
  const rows = await Promise.all(RUNS.map(async (r) => {
    const rc = await read.getTransactionReceipt(r.tx).catch(() => null);
    return { ok: rc ? rc.status === 1 : null, title: SCENARIOS[r.kind].title, verdict: r.verdict === "allowed" ? r.result : r.verdict.replace(/0x\w{40}/g, short), block: rc?.blockNumber, href: scan(r.tx), tx: r.tx };
  }));
  count.base = rows.map((r) => r.ok);
  $("rowsBase").replaceChildren(...rows.map(row));
  tally();
}
// The list of runs is published next to this page by .github/workflows/pages.yml; each state is read from Hedera's mirror node.
async function hederaRecord() {
  const list = await (await fetch("./data/hedera-testnet.runs.json")).json();
  const rows = await Promise.all(list.map(async (r) => {
    const live = await fetch(`https://testnet.mirrornode.hedera.com/api/v1/contracts/results/${r.tx}`, { signal: AbortSignal.timeout(8000) }).then((x) => x.json()).catch(() => null);
    return { ok: live?.result ? live.result === "SUCCESS" : null, title: r.title, verdict: r.verdict, block: live?.block_number ?? r.block, href: `https://hashscan.io/testnet/transaction/${r.tx}`, tx: r.tx };
  }));
  count.hedera = rows.map((r) => r.ok);
  $("rowsHedera").replaceChildren(...rows.map(row));
  tally();
}
baseRecord().catch(() => {});
hederaRecord().catch(() => { $("hedera").hidden = true; });
all(".tabs button").forEach((b) => b.addEventListener("click", () => {
  all(".tabs button").forEach((x) => x.setAttribute("aria-selected", String(x === b)));
  for (const id of ["base", "hedera"]) $("panel-" + id).hidden = id !== b.dataset.net;
}));
for (const [id, a] of [["lVault", CFG.vault], ["lGuard", CFG.guard]]) { $(id).href = scan(a, "address"); $(id).textContent = short(a); }

// ------------------------------------------------------------------ for the vault's owner: sign the same batch and send it

let signer = null;
async function connect() {
  if (!window.ethereum) return alert("No wallet found in this browser.");
  await window.ethereum.request({ method: "eth_requestAccounts" });
  try {
    await window.ethereum.request({ method: "wallet_switchEthereumChain", params: [{ chainId: CFG.chainHex }] });
  } catch (e) {
    if (e.code !== 4902) throw e;
    await window.ethereum.request({ method: "wallet_addEthereumChain", params: [{
      chainId: CFG.chainHex, chainName: CFG.chainName, rpcUrls: [CFG.rpc],
      nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 }, blockExplorerUrls: [CFG.explorer] }] });
  }
  signer = await new E.BrowserProvider(window.ethereum).getSigner();
  $("connect").textContent = "connected: " + short(await signer.getAddress());
  $("send").hidden = false;
}
async function send() {
  if (busy || !chosen) return;
  busy = true;
  try {
    const me = await signer.getAddress(), now = (await read.getBlock("latest")).timestamp;
    const calls = demo.buildCalls(chosen, AMOUNT, await demo.quote(read, AMOUNT), now), deadline = BigInt(now + 3600);
    const td = demo.typedData(me, calls, await demo.nonce(read), deadline);
    answer("wait", "SIGN IT", "The wallet asks for a signature under the whole batch.");
    const data = demo.executeData(calls, deadline, await signer.signTypedData(td.domain, td.types, td.value));
    const no = await demo.simulate(read, me, data);
    answer(no ? "no" : "wait", no ? "REFUSED" : "SEND IT", (no ? `The ${no.by} refuses it: ${no.name}. ` : "") + "Confirm in the wallet: the result goes on the chain either way.");
    const tx = await signer.sendTransaction({ to: CFG.vault, data, gasLimit: 900_000n });
    const done = await read.waitForTransaction(tx.hash);
    answer(done.status ? "ok" : "no", done.status ? "DONE" : "REVERTED", done.status ? "The swap is on the chain." : "It is on the chain, and nothing left the vault.",
      h("p", { class: "proof" }, out(scan(tx.hash), tx.hash)));
    refresh().catch(() => {});
  } catch (e) {
    answer("alarm", "STOPPED", "Nothing was sent.", h("p", { class: "proof" }, why(e)));
  }
  busy = false;
}
$("connect").addEventListener("click", (e) => { e.preventDefault(); connect().catch((x) => alert(why(x))); });
$("send").addEventListener("click", send);

const top = () => document.body.classList.toggle("scrolled", scrollY > 30);
addEventListener("scroll", top, { passive: true });
top();

// ------------------------------------------------------------------ sections come in as they are reached; the scene last: the page works without it

const seen = new IntersectionObserver((es) => es.forEach((e) => { if (e.isIntersecting) { e.target.classList.add("in"); seen.unobserve(e.target); } }), { threshold: 0.12 });
all(".rise").forEach((el) => seen.observe(el));
new IntersectionObserver(([e]) => e.target.classList.toggle("near", e.isIntersecting)).observe($("path")); // moves only while in view
import("./scene.js").then(({ createScene }) => {
  scene = createScene($("scene"), { agent: $("tagAgent"), market: $("tagMarket"), vault: $("tagVault") }, $("free"), { calm });
  document.body.classList.add("deep");
}).catch((e) => { console.warn("the page goes on without the 3D scene:", e); document.body.classList.add("flat"); });
