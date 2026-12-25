// Step 1 of the Hedera testnet demo (run before script/DeployHederaTestnet.s.sol).
// Creates, with the founder's testnet key:
//   - hUSD: a Hedera Token Service token (6 decimals, 1,000,000 supply, treasury = founder) WITHOUT admin,
//     supply, wipe, freeze or pause keys: nobody can mint more, freeze or wipe it;
//   - an HCS topic, the vault's public agent journal: every demo batch and its verdict is posted there
//     (only the founder's key can post).
// Writes deployments/hedera-testnet.setup.json.
//
//   cd script/hedera && npm install && OWNER_PK=0x... node setup.mjs
import fs from "node:fs";
import {
  AccountId, Client, Hbar, PrivateKey, TokenCreateTransaction, TokenSupplyType, TokenType, TopicCreateTransaction,
} from "@hashgraph/sdk";
import { ethers } from "ethers";

const MIRROR = "https://testnet.mirrornode.hedera.com/api/v1";
const OUT = new URL("../../deployments/hedera-testnet.setup.json", import.meta.url);

const pk = process.env.OWNER_PK;
if (!pk) throw new Error("OWNER_PK missing");
const evm = new ethers.Wallet(pk).address;
const acct = await (await fetch(`${MIRROR}/accounts/${evm}`)).json();
if (!acct.account) throw new Error(`no Hedera account for ${evm} yet: fund it from the faucet first`);
const operatorId = AccountId.fromString(acct.account);
const key = PrivateKey.fromStringECDSA(pk.replace(/^0x/, ""));
const client = Client.forTestnet().setOperator(operatorId, key);

const token = await (
  await new TokenCreateTransaction()
    .setTokenName("EPK Demo USD (HTS)")
    .setTokenSymbol("hUSD")
    .setTokenType(TokenType.FungibleCommon)
    .setDecimals(6)
    .setInitialSupply(1_000_000_000_000) // 1,000,000.000000
    .setSupplyType(TokenSupplyType.Finite)
    .setMaxSupply(1_000_000_000_000)
    .setTreasuryAccountId(operatorId)
    .setTokenMemo("EPK x Hedera demo token: no admin, supply, wipe, freeze or pause key")
    .setMaxTransactionFee(new Hbar(40))
    .execute(client)
).getReceipt(client);

const topic = await (
  await new TopicCreateTransaction()
    .setTopicMemo("EPK vault agent journal (EPK Integrations)")
    .setSubmitKey(key.publicKey)
    .setMaxTransactionFee(new Hbar(5))
    .execute(client)
).getReceipt(client);

const out = {
  network: "hedera-testnet",
  owner: evm,
  ownerAccountId: operatorId.toString(),
  husdTokenId: token.tokenId.toString(),
  husd: "0x" + token.tokenId.toSolidityAddress(),
  journalTopicId: topic.topicId.toString(),
};
fs.writeFileSync(OUT, JSON.stringify(out, null, 2) + "\n");
console.log(JSON.stringify(out, null, 2));
client.close();
