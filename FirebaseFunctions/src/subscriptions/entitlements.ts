//
//  entitlements.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {randomUUID} from "node:crypto";
import {replayRef} from "./replayRetention";
import {getFirestore, Timestamp, type Transaction}
  from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {getAuth} from "firebase-admin/auth";
import {markerMatches, subscriptionCollection as col,
  subscriptionDomainForIdentity,
  type SubscriptionDomain} from "./reviewSubscriptionScope";
import {officialAppleAdapter, validOriginalID, validToken, products,
  type AppleAdapter, type AppleEnvironment, type SubscriptionStatus,
  type VerifiedSubscription} from "./apple";

const maxChains = 32;
const syncWindowMs = 60_000;
const maxSyncsPerWindow = 10;
type Chain = VerifiedSubscription & {uid: string};
type Result = {status: SubscriptionStatus; validUntilMillis: number};

/** @param {string} uid authenticated UID
 * @return {string} canonical document identity
 */
function validUID(uid: string): string {
  if (typeof uid !== "string" || !uid || uid.length > 128 ||
      /[/\\]/.test(uid) || uid === "." || uid === "..") {
    throw new HttpsError("permission-denied", "操作できません。");
  }
  return uid;
}

/** @param {AppleEnvironment} environment exact Apple environment
 * @param {string} id Apple original chain
 * @return {string} unique namespace identifier
 */
function chainID(environment: AppleEnvironment, id: string): string {
  if (!["Production", "Sandbox"].includes(environment) ||
      !validOriginalID(id)) {
    throw new Error("invalid Apple chain");
  }
  return environment + ":" + id;
}

/** @param {SubscriptionDomain} domain server-selected scope
 * @param {AppleEnvironment} environment verified Apple environment
 */
function requireScopeEnvironment(domain: SubscriptionDomain,
  environment: AppleEnvironment): void {
  const project = process.env.GCLOUD_PROJECT;
  if ((domain === "review" && environment !== "Sandbox") ||
      (domain === "ordinary" && project === "mahjongrate" &&
        environment !== "Production") ||
      (domain === "ordinary" && project === "mahjongrate-test" &&
        environment !== "Sandbox")) throw new Error("wrong Apple domain");
}

/** @param {Transaction} tx current transaction
 * @param {string} uid authenticated or bound account
 * @param {SubscriptionDomain} domain server scope
 * @return {Promise<boolean>} marker matches scope
 */
async function domainMatches(tx: Transaction, uid: string,
  domain: SubscriptionDomain): Promise<boolean> {
  const marker = await tx.get(getFirestore().doc("reviewQAAccounts/" + uid));
  return markerMatches(domain, marker.exists);
}

/** Issue a stable server-generated UUID and reserve its reverse map atomically.
 * @param {string} uid verified caller
 * @param {SubscriptionDomain} domain trusted scope
 * @return {Promise<string>} existing or newly generated UUID
 */
export async function issueTokenCore(uid: string,
  domain: SubscriptionDomain = "ordinary"): Promise<string> {
  validUID(uid);
  const db = getFirestore();
  const ref = db.doc(col(domain, "AccountTokens") + "/" + uid);
  const proposed = randomUUID();
  return db.runTransaction(async (tx) => {
    const lock = await tx.get(db.doc("accountDeletionLocks/" + uid));
    const member = await tx.get(db.doc("members/" + uid));
    const current = await tx.get(ref);
    if (lock.exists || !member.exists ||
        !await domainMatches(tx, uid, domain)) {
      throw new HttpsError("permission-denied", "操作できません。");
    }
    const token = current.exists ? current.get("appAccountToken") : proposed;
    if (!validToken(token)) throw new Error("invalid token ledger");
    const reverseRef = db.doc(col(domain, "TokenOwners") + "/" + token);
    const reverse = await tx.get(reverseRef);
    const retired = await tx.get(replayRef(db, domain, "token", token));
    if (retired.exists) throw new Error("retired token");
    if (current.exists) {
      if (current.get("uid") !== uid || reverse.get("uid") !== uid) {
        throw new Error("inconsistent token ledger");
      }
      return token;
    }
    if (reverse.exists) throw new Error("token collision");
    tx.create(ref, {uid, appAccountToken: token});
    tx.create(reverseRef, {uid});
    return token;
  });
}

/** @param {Chain} row verified chain state
 * @param {string} uid expected UID
 * @return {boolean} valid persistent state
 */
function validChain(row: Chain, uid: string): boolean {
  return row.uid === uid && validOriginalID(row.originalTransactionId) &&
    ["Production", "Sandbox"].includes(row.environment) &&
    validToken(row.appAccountToken) &&
    (products as readonly string[]).includes(row.productID) &&
    ["active", "grace", "expired", "billingRetry", "revoked"]
      .includes(row.status) &&
    [row.validUntilMillis, row.signedAtMillis, row.refreshStartedMillis]
      .every((m) => Number.isSafeInteger(m) && m > 0);
}

/** Source watermark prevents late snapshots/replay extending access.
 * At equal signed watermark, inactive wins over conflicting active state.
 * @param {Chain | undefined} old existing state
 * @param {Chain} incoming verified newer snapshot candidate
 * @return {Chain} state to preserve
 */
export function chooseChain(old: Chain | undefined, incoming: Chain): Chain {
  if (!old) return incoming;
  if (incoming.signedAtMillis < old.signedAtMillis) return old;
  if (incoming.signedAtMillis > old.signedAtMillis) return incoming;
  const eligible = (c: Chain) => c.status === "active" || c.status === "grace";
  if (eligible(old) !== eligible(incoming)) {
    return eligible(old) ? incoming : old;
  }
  return incoming.refreshStartedMillis >= old.refreshStartedMillis ?
    incoming : old;
}

/** @param {Chain[]} chains all bounded uid chains
 * @param {number} now server clock
 * @return {Result} aggregate subscription state
 */
export function aggregateChains(chains: Chain[], now: number): Result {
  const paid = chains.filter((c) => (c.status === "active" ||
    c.status === "grace") && c.validUntilMillis > now)
    .sort((a, b) => b.validUntilMillis - a.validUntilMillis);
  const best = paid[0] ?? [...chains].sort((a, b) =>
    b.signedAtMillis - a.signedAtMillis)[0];
  if (!best) return {status: "expired", validUntilMillis: now};
  const status = !paid.length && (best.status === "active" ||
    best.status === "grace") ? "expired" : best.status;
  return {status, validUntilMillis: best.validUntilMillis};
}

/** Recheck UID/transaction binding and deletion lock in the same write txn.
 * @param {Transaction} tx transaction
 * @param {string} uid verified or bound user
 * @param {VerifiedSubscription} state Apple authoritative state
 * @param {boolean} mayBind true only for explicit authenticated purchase
 * @param {SubscriptionDomain} domain trusted scope
 * @return {Promise<Result | undefined>} aggregate or deleted-account no grant
 */
async function persist(tx: Transaction, uid: string,
  state: VerifiedSubscription, mayBind: boolean,
  domain: SubscriptionDomain): Promise<Result | undefined> {
  validUID(uid);
  requireScopeEnvironment(domain, state.environment);
  const db = getFirestore();
  const key = chainID(state.environment, state.originalTransactionId);
  const binding = db.doc(col(domain, "TransactionOwners") + "/" + key);
  const tokenRef = db.doc(col(domain, "AccountTokens") + "/" + uid);
  const reverseRef = db.doc(col(domain, "TokenOwners") + "/" +
    state.appAccountToken);
  const lock = await tx.get(db.doc("accountDeletionLocks/" + uid));
  const member = await tx.get(db.doc("members/" + uid));
  const existing = await tx.get(binding);
  const token = await tx.get(tokenRef);
  const reverse = await tx.get(reverseRef);
  const retiredToken = await tx.get(replayRef(db, domain, "token",
    state.appAccountToken));
  const retiredChain = await tx.get(replayRef(db, domain, "chain", key));
  if (lock.exists || !member.exists ||
      !await domainMatches(tx, uid, domain)) {
    if (!mayBind) return;
    throw new HttpsError("permission-denied", "操作できません。");
  }
  if (retiredToken.exists || retiredChain.exists ||
      !validToken(state.appAccountToken) ||
      token.get("uid") !== uid ||
      token.get("appAccountToken") !== state.appAccountToken ||
      reverse.get("uid") !== uid ||
      (existing.exists && (existing.get("uid") !== uid ||
        existing.get("appAccountToken") !== state.appAccountToken)) ||
      (!existing.exists && !mayBind)) {
    throw new HttpsError("permission-denied", "購入を関連付けられません。");
  }
  const chainsRef = db.collection(col(domain, "States") + "/" +
    uid + "/chains");
  const snapshots = await tx.get(chainsRef.limit(maxChains + 1));
  if (snapshots.size > maxChains) throw new Error("too many chains");
  const rows = snapshots.docs.map((d) => d.data() as Chain);
  if (!rows.every((row) => validChain(row, uid) &&
      row.environment === state.environment)) {
    throw new Error("invalid chain state");
  }
  const incoming: Chain = {...state, uid};
  if (!validChain(incoming, uid)) throw new Error("invalid Apple state");
  const old = rows.find((row) => chainID(row.environment,
    row.originalTransactionId) === key);
  if (!old && rows.length >= maxChains) throw new Error("chain limit");
  const chosen = chooseChain(old, incoming);
  const next = [...rows.filter((row) => chainID(row.environment,
    row.originalTransactionId) !== key), chosen];
  const now = Date.now();
  const result = aggregateChains(next, now);
  if (!existing.exists) {
    tx.create(binding, {uid, appAccountToken: state.appAccountToken});
  }
  tx.set(chainsRef.doc(key), chosen);
  const entitlement = db.doc(col(domain, "Entitlements") + "/" + uid);
  if ((result.status === "active" || result.status === "grace") &&
      result.validUntilMillis > now) {
    tx.set(entitlement, {schemaVersion: 1, uid, status: result.status,
      validUntil: Timestamp.fromMillis(result.validUntilMillis),
      verifiedAt: Timestamp.fromMillis(now)});
  } else {
    // Missing entitlement is the known-free state, never a stale grant.
    tx.delete(entitlement);
  }
  return result;
}

/** Only tests inject a local adapter into this internal service.
 * Production Callable obtains it from officialAppleAdapter exclusively.
 * @param {string} uid verified user UID
 * @param {string} signedTransactionInfo Apple JWS
 * @param {AppleAdapter} apple verified Apple interface
 * @param {SubscriptionDomain} domain trusted scope
 * @return {Promise<Result>} minimal state
 */
export async function syncCore(uid: string, signedTransactionInfo: string,
  apple: AppleAdapter,
  domain: SubscriptionDomain = "ordinary"): Promise<Result> {
  validUID(uid);
  const db = getFirestore();
  const signed = await apple.verifyTransaction(signedTransactionInfo);
  requireScopeEnvironment(domain, signed.environment);
  // Reject unauthorized token/chain before the potentially billed API query.
  await db.runTransaction(async (tx) => {
    const lock = await tx.get(db.doc("accountDeletionLocks/" + uid));
    const member = await tx.get(db.doc("members/" + uid));
    const tokenRef = db.doc(col(domain, "AccountTokens") + "/" + uid);
    const token = await tx.get(tokenRef);
    const reverse = await tx.get(db.doc(col(domain, "TokenOwners") + "/" +
      signed.appAccountToken));
    const bind = await tx.get(db.doc(col(domain, "TransactionOwners") + "/" +
      chainID(signed.environment, signed.originalTransactionId)));
    const retiredToken = await tx.get(replayRef(db, domain, "token",
      signed.appAccountToken));
    const retiredChain = await tx.get(replayRef(db, domain, "chain",
      chainID(signed.environment, signed.originalTransactionId)));
    if (retiredToken.exists || retiredChain.exists ||
        lock.exists || !member.exists ||
        !await domainMatches(tx, uid, domain) || token.get("uid") !== uid ||
        reverse.get("uid") !== uid ||
        token.get("appAccountToken") !== signed.appAccountToken ||
        (bind.exists && bind.get("uid") !== uid)) {
      throw new HttpsError("permission-denied", "購入を関連付けられません。");
    }
    // Limit billable upstream requests on the existing private token doc.
    const now = Date.now();
    const start = token.get("syncWindowStartedMillis") ?? 0;
    const count = token.get("syncCount") ?? 0;
    if (!Number.isSafeInteger(start) || start < 0 || start > now ||
        !Number.isSafeInteger(count) || count < 0 ||
        count > maxSyncsPerWindow) throw Error("invalid sync limiter");
    const active = now - start < syncWindowMs;
    if (active && count >= maxSyncsPerWindow) {
      throw new HttpsError("resource-exhausted", "Retry later.");
    }
    tx.update(tokenRef, {syncWindowStartedMillis: active ? start : now,
      syncCount: active ? count + 1 : 1});
  });
  const state = await apple.latestSubscription(signed.originalTransactionId);
  if (state.environment !== signed.environment ||
      state.originalTransactionId !== signed.originalTransactionId ||
      state.appAccountToken !== signed.appAccountToken ||
      state.signedAtMillis < signed.signedAtMillis) {
    throw new Error("Apple subscription history mismatch");
  }
  const result = await db.runTransaction((tx) =>
    persist(tx, uid, state, true, domain));
  if (!result) throw new Error("account deleted");
  return result;
}

/** Notification reconciliation never claims an unbound original transaction.
 * @param {string} originalTransactionId Apple original chain
 * @param {AppleEnvironment} environment exact environment
 * @param {AppleAdapter} apple trusted adapter
 * @param {number | undefined} minimumSignedMillis notification watermark
 * @param {SubscriptionDomain} domain trusted scope
 * @return {Promise<object>} result
 */
export async function reconcileCore(originalTransactionId: string,
  environment: AppleEnvironment, apple: AppleAdapter,
  minimumSignedMillis?: number,
  domain: SubscriptionDomain = "ordinary"):
  Promise<{bound: boolean; status?: string}> {
  const db = getFirestore();
  requireScopeEnvironment(domain, environment);
  const key = chainID(environment, originalTransactionId);
  const mapped = await db.doc(col(domain, "TransactionOwners") + "/" +
    key).get();
  if (!mapped.exists) return {bound: false};
  const uid = validUID(mapped.get("uid"));
  const marker = await db.doc("reviewQAAccounts/" + uid).get();
  if (!markerMatches(domain, marker.exists) ||
      (await db.doc("accountDeletionLocks/" + uid).get()).exists) {
    return {bound: true, status: "deleted"};
  }
  const state = await apple.latestSubscription(originalTransactionId);
  if (state.environment !== environment ||
      state.originalTransactionId !== originalTransactionId ||
      state.appAccountToken !== mapped.get("appAccountToken") ||
      (minimumSignedMillis !== undefined &&
        state.signedAtMillis < minimumSignedMillis)) {
    throw new Error("Apple subscription history mismatch");
  }
  const result = await db.runTransaction((tx) =>
    persist(tx, uid, state, false, domain));
  return {bound: true, status: result?.status ?? "deleted"};
}

/** Production reconciliation always uses official Apple verification.
 * @param {string} originalTransactionId Apple original chain
 * @param {AppleEnvironment} environment verified notification environment
 * @param {number | undefined} minimumSignedMillis verified watermark
 * @param {SubscriptionDomain} domain trusted endpoint scope
 * @return {Promise<object>} minimal outcome
 */
export async function reconcileBoundTransaction(originalTransactionId: string,
  environment: AppleEnvironment, minimumSignedMillis?: number,
  domain: SubscriptionDomain = "ordinary"):
  Promise<{bound: boolean; status?: string}> {
  const adapter = officialAppleAdapter(domain);
  requireScopeEnvironment(domain, environment);
  const db = getFirestore();
  const key = chainID(environment, originalTransactionId);
  const binding = await db.doc(col(domain,
    "TransactionOwners") + "/" + key).get();
  if (!binding.exists) return {bound: false};
  const uid = validUID(binding.get("uid"));
  const marker = await db.doc("reviewQAAccounts/" + uid).get();
  let user;
  try {
    user = await getAuth().getUser(uid);
  } catch (err) {
    if ((err as {code?: string}).code === "auth/user-not-found") {
      return {bound: true, status: "deleted"};
    }
    throw err;
  }
  const liveClaim = user.customClaims?.reviewQA;
  const actual = subscriptionDomainForIdentity(process.env.GCLOUD_PROJECT,
    process.env.MAHJONG_APPLE_REVIEW_ENABLED === "true", liveClaim,
    liveClaim, marker.exists);
  if (user.disabled || !user.emailVerified || actual !== domain) {
    return {bound: true, status: "deleted"};
  }
  // Marker/lock are checked again by the actual grant transaction. Removing
  // marker/locking first is mandatory when retiring a review account.
  return reconcileCore(originalTransactionId, environment, adapter,
    minimumSignedMillis, domain);
}
