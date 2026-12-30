//
//  replayRetention.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {createHash} from "node:crypto";
import {getFirestore, Timestamp, type Firestore, type Transaction}
  from "firebase-admin/firestore";
import {subscriptionCollection as col, type SubscriptionDomain}
  from "./reviewSubscriptionScope";
import {validOriginalID, validToken} from "./apple";

const retentionMs = 30 * 24 * 60 * 60 * 1000;
const maxChains = 32;
const maxSweep = 100;

/** SHA256 domain-separated identifiers: pseudonyms, not a claim of anonymity.
 * @param {SubscriptionDomain} domain trusted subscription scope
 * @param {"token" | "chain"} kind identifier class
 * @param {string} value opaque UUID or environment:original transaction ID
 * @return {string} hash without storing the identifier in plaintext
 */
export function replayKey(domain: SubscriptionDomain,
  kind: "token" | "chain", value: string): string {
  return createHash("sha256").update(
    "mahjongrate-replay-v1\0" + domain + "\0" + kind + "\0" + value,
  ).digest("hex");
}

/** @param {Firestore} db database
 * @param {SubscriptionDomain} domain trusted scope
 * @param {"token" | "chain"} kind identifier class
 * @param {string} value canonical identifier
 * @return {object} server-only tombstone reference
 */
export function replayRef(db: Firestore, domain: SubscriptionDomain,
  kind: "token" | "chain", value: string) {
  return db.doc(col(domain, "ReplayTombstones") + "/" +
    replayKey(domain, kind, value));
}

/** The caller already holds the account deletion lock. Complete all reads
 * before writes, remove only consistent own bindings, and abort on corruption.
 * @param {Transaction} tx deletion transaction
 * @param {string} uid account being deleted
 * @param {SubscriptionDomain} domain validated account scope
 * @param {number} now trusted server clock in milliseconds
 */
export async function retireSubscription(tx: Transaction, uid: string,
  domain: SubscriptionDomain, now: number): Promise<void> {
  const db = getFirestore();
  const accountRef = db.doc(col(domain, "AccountTokens") + "/" + uid);
  const token = await tx.get(accountRef);
  const chains = await tx.get(db.collection(col(domain, "States") +
    "/" + uid + "/chains").limit(maxChains + 1));
  const mappings = await tx.get(db.collection(col(domain, "TransactionOwners"))
    .where("uid", "==", uid).limit(maxChains + 1));
  const reverse = await tx.get(db.collection(col(domain, "TokenOwners"))
    .where("uid", "==", uid).limit(2));
  const ownToken = token.get("appAccountToken");
  if (!Number.isSafeInteger(now) || now <= 0 ||
      chains.size > maxChains || mappings.size !== chains.size ||
      (token.exists && (token.get("uid") !== uid ||
        !validToken(ownToken) || reverse.size !== 1 ||
        reverse.docs[0].id !== ownToken)) ||
      (!token.exists && (chains.size || mappings.size || reverse.size))) {
    throw new Error("Inconsistent retired subscription ledger");
  }
  let latestExpiry = now;
  const bindings = new Map(mappings.docs.map((d) => [d.id, d]));
  const tombstones: Array<{key: string; expiry: number}> = [];
  for (const chain of chains.docs) {
    const data = chain.data();
    const environment = data.environment;
    const key = environment + ":" + data.originalTransactionId;
    const binding = bindings.get(key);
    if (chain.id !== key || data.uid !== uid ||
        !["Production", "Sandbox"].includes(environment) ||
        (domain === "review" && environment !== "Sandbox") ||
        !validOriginalID(data.originalTransactionId) ||
        data.appAccountToken !== ownToken ||
        !binding || binding.get("appAccountToken") !== ownToken ||
        !Number.isSafeInteger(data.validUntilMillis) ||
        data.validUntilMillis <= 0 ||
        !Number.isSafeInteger(data.signedAtMillis) ||
        data.signedAtMillis <= 0) {
      throw new Error("Inconsistent retired subscription chain");
    }
    const expiry = Math.max(now, data.validUntilMillis);
    latestExpiry = Math.max(latestExpiry, expiry);
    tombstones.push({key, expiry});
  }
  // No new secret. A deleted UUID can never be chosen by a new user:
  // issuance is server-random, and sync requires exact signed token+reverse
  // ownership. The finite hash ledger adds explicit replay/collision denial.
  for (const row of tombstones) {
    tx.set(replayRef(db, domain, "chain", row.key), {
      schemaVersion: 1,
      expiresAt: Timestamp.fromMillis(row.expiry + retentionMs),
    });
  }
  if (token.exists) {
    tx.set(replayRef(db, domain, "token", ownToken), {
      schemaVersion: 1,
      expiresAt: Timestamp.fromMillis(latestExpiry + retentionMs),
    });
    tx.delete(reverse.docs[0].ref);
    tx.delete(accountRef);
  }
  for (const chain of chains.docs) tx.delete(chain.ref);
  for (const mapping of mappings.docs) tx.delete(mapping.ref);
  tx.delete(db.doc(col(domain, "Entitlements") + "/" + uid));
}

/** Bounded helper for a separately approved scheduled invocation. No TTL
 * is configured here and expiry alone does not physically erase a document.
 * @param {Firestore} db database
 * @param {SubscriptionDomain} domain trusted namespace
 * @param {number} now trusted server clock in milliseconds
 * @return {Promise<number>} number deleted (no identifiers logged)
 */
export async function sweepReplayTombstones(db: Firestore,
  domain: SubscriptionDomain, now: number): Promise<number> {
  if (!Number.isSafeInteger(now) || now <= 0) {
    throw new Error("Invalid replay cleanup time");
  }
  const cutoff = Timestamp.fromMillis(now);
  const rows = await db.collection(col(domain, "ReplayTombstones"))
    .where("expiresAt", "<=", cutoff).limit(maxSweep).get();
  return db.runTransaction(async (tx) => {
    const current = await Promise.all(rows.docs.map((row) => tx.get(row.ref)));
    let deleted = 0;
    for (const row of current) {
      const data = row.data();
      if (!data || !/^[a-f0-9]{64}$/.test(row.id) ||
          Object.keys(data).length !== 2 || data.schemaVersion !== 1 ||
          !(data.expiresAt instanceof Timestamp) ||
          data.expiresAt.toMillis() > now) continue;
      tx.delete(row.ref);
      deleted++;
    }
    return deleted;
  });
}
