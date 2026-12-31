//
//  retentionMaintenance.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {randomUUID} from "node:crypto";
import {type Auth} from "firebase-admin/auth";
import {Timestamp, type Firestore, type Transaction,
  type DocumentSnapshot, type Query} from "firebase-admin/firestore";
import {getStorage} from "firebase-admin/storage";
import {retireCompletedAccountLock, completedAccountLockRetentionMs}
  from "../cleanup/completedAccountLockRetirement";
import {subscriptionCollection, type SubscriptionDomain}
  from "../subscriptions/reviewSubscriptionScope";

const controlPath = "retentionMaintenance/control";
const gatePath = "retentionMaintenance/daily";
const dayMs = 24 * 60 * 60 * 1000;
const leaseMs = 2 * 60 * 60 * 1000;
const jstOffsetMs = 9 * 60 * 60 * 1000;
const replayLimit = 25;
const lockLimit = 3;

type Bucket = ReturnType<ReturnType<typeof getStorage>["bucket"]>;
type Cursor = Timestamp | null;
type Cursors = {ordinaryCursor: Cursor; reviewCursor: Cursor;
  lockCursor: Cursor};
type Gate = Cursors & {schemaVersion: 1; attemptDay: number;
  leaseToken: string; leaseUntil: Timestamp};
type Lease = {token: string; day: number; cursors: Cursors};
type Summary = {state: "disabled" | "busy" | "budget" | "complete" | "partial";
  ordinaryDeleted: number; reviewDeleted: number;
  locksRetired: number; locksRetained: number; failed: number};

/** @param {DocumentSnapshot} row exact server-only policy
 * @return {boolean} explicit active policy and no global legal hold
 */
function enabled(row: DocumentSnapshot): boolean {
  const d = row.data();
  return !!d && Object.keys(d).length === 3 && d.schemaVersion === 1 &&
    d.enabled === true && d.globalHold === false;
}

/** @param {unknown} value possible time-only cursor
 * @return {boolean} valid cursor
 */
function validCursor(value: unknown): value is Cursor {
  return value === null || (value instanceof Timestamp &&
    value.toMillis() > 0);
}

/** @param {DocumentSnapshot} row current gate
 * @return {Gate | undefined} exact valid gate
 */
function readGate(row: DocumentSnapshot): Gate | undefined {
  const d = row.data();
  if (!d || Object.keys(d).length !== 7 || d.schemaVersion !== 1 ||
      !Number.isSafeInteger(d.attemptDay) || d.attemptDay <= 0 ||
      typeof d.leaseToken !== "string" ||
      !/^[a-f0-9-]{36}$/.test(d.leaseToken) ||
      !(d.leaseUntil instanceof Timestamp) ||
      !validCursor(d.ordinaryCursor) || !validCursor(d.reviewCursor) ||
      !validCursor(d.lockCursor)) return;
  return d as Gate;
}

/** Claim at most one attempt per JST calendar day. Failure waits until the
 * next day, avoiding retry storms. No writes if disabled/malformed/busy.
 * @param {Firestore} db Firestore
 * @param {number} now server invocation time
 * @return {Promise<Lease | "disabled" | "busy">} exact claim outcome
 */
async function claim(db: Firestore, now: number):
  Promise<Lease | "disabled" | "busy"> {
  const day = Math.floor((now + jstOffsetMs) / dayMs);
  const proposed = randomUUID();
  return db.runTransaction(async (tx) => {
    const policy = await tx.get(db.doc(controlPath));
    if (!enabled(policy)) return "disabled";
    const ref = db.doc(gatePath);
    const current = await tx.get(ref);
    const previous = readGate(current);
    if (current.exists && !previous) return "busy";
    if (previous && (previous.attemptDay >= day ||
        previous.leaseUntil.toMillis() > now)) return "busy";
    const cursors: Cursors = {
      ordinaryCursor: previous?.ordinaryCursor ?? null,
      reviewCursor: previous?.reviewCursor ?? null,
      lockCursor: previous?.lockCursor ?? null,
    };
    tx.set(ref, {schemaVersion: 1, attemptDay: day, leaseToken: proposed,
      leaseUntil: Timestamp.fromMillis(now + leaseMs), ...cursors});
    return {token: proposed, day, cursors};
  }, {maxAttempts: 3});
}

/** Time and policy/lease checks in every destructive transaction.
 * @param {Firestore} db Firestore
 * @param {Transaction} tx transaction
 * @param {Lease} lease owned lease
 * @param {number} deadline wall-clock deadline
 * @return {Promise<boolean>} may commit
 */
async function canDelete(db: Firestore, tx: Transaction, lease: Lease,
  deadline: number): Promise<boolean> {
  if (Date.now() >= deadline) return false;
  const policy = await tx.get(db.doc(controlPath));
  const gate = readGate(await tx.get(db.doc(gatePath)));
  return Date.now() < deadline && enabled(policy) &&
    gate?.leaseToken === lease.token && gate.attemptDay === lease.day &&
    gate.leaseUntil.toMillis() > Date.now();
}

/** Only timestamps, never UID or purchase identifiers, persist as cursors.
 * A full page advances; short page or invalid timestamp wraps next day.
 * @param {Query} base query ordered by target timestamp
 * @param {Cursor} cursor prior cursor
 * @param {number} limit page cap
 * @return {Promise<object>} bounded page
 */
async function page(base: Query, cursor: Cursor, limit: number) {
  const q = cursor ? base.startAfter(cursor) : base;
  return q.limit(limit).get();
}

/** @param {DocumentSnapshot | undefined} row last completed candidate
 * @param {string} field timestamp field
 * @return {Cursor} safe cursor without identity
 */
function nextCursor(row: DocumentSnapshot | undefined, field: string): Cursor {
  const v = row?.get(field);
  return validCursor(v) ? v : null;
}

/** @param {Firestore} db database
 * @param {Lease} lease current lease
 * @param {SubscriptionDomain} domain trusted scope
 * @param {number} now candidate epoch time
 * @param {number} deadline wall clock limit
 * @return {Promise<object>} bounded result/cursor
 */
async function sweepReplay(db: Firestore, lease: Lease,
  domain: SubscriptionDomain, now: number, deadline: number) {
  const cursor = domain === "ordinary" ? lease.cursors.ordinaryCursor :
    lease.cursors.reviewCursor;
  const rows = await page(db.collection(subscriptionCollection(domain,
    "ReplayTombstones")).where("expiresAt", "<=", Timestamp.fromMillis(now))
    .orderBy("expiresAt"), cursor, replayLimit);
  if (rows.empty) return {deleted: 0, cursor: null, allowed: true};
  const result = await db.runTransaction(async (tx) => {
    const live = await Promise.all(rows.docs.map((row) => tx.get(row.ref)));
    if (!await canDelete(db, tx, lease, deadline)) {
      return {deleted: 0, allowed: false};
    }
    let deleted = 0;
    for (const row of live) {
      const d = row.data();
      // Strict exact schema: malformed entries and explicit legalHold
      // (an extra field) are preserved, even if the expiry is past.
      if (!d || Object.keys(d).length !== 2 || d.schemaVersion !== 1 ||
          !/^[a-f0-9]{64}$/.test(row.id) ||
          !(d.expiresAt instanceof Timestamp) ||
          d.expiresAt.toMillis() <= 0 || d.expiresAt.toMillis() > now) continue;
      tx.delete(row.ref);
      deleted++;
    }
    return {deleted, allowed: true};
  }, {maxAttempts: 1});
  return {...result, cursor: result.allowed ?
    (rows.size < replayLimit ? null :
      nextCursor(rows.docs[rows.docs.length - 1], "expiresAt")) : cursor};
}

/** Release only one's own lease, and persist no identity in daily cursors.
 * @param {Firestore} db database
 * @param {Lease} lease current lease
 */
async function finish(db: Firestore, lease: Lease): Promise<void> {
  await db.runTransaction(async (tx) => {
    const ref = db.doc(gatePath);
    const state = readGate(await tx.get(ref));
    if (state?.leaseToken !== lease.token ||
        state.attemptDay !== lease.day) return;
    tx.update(ref, {...lease.cursors, leaseUntil: Timestamp.now()});
  }, {maxAttempts: 1});
}

/** Existing hourly scheduled function may call this only after its original
 * work. Default disabled. Hard bound per attempted day: two 25-doc pages,
 * one 3-doc account page; no unbounded loops or automatic TTL configuration.
 * @param {number} now trusted invocation time
 * @param {number} deadline wall clock budget
 * @param {Auth} auth Admin Auth
 * @param {Firestore} db Firestore
 * @param {Bucket} bucket exact Storage bucket
 * @return {Promise<Summary>} aggregate counters, never identifiers
 */
export async function runRetentionMaintenance(now: number, deadline: number,
  auth: Auth, db: Firestore, bucket: Bucket): Promise<Summary> {
  if (!Number.isSafeInteger(now) || now <= 0 ||
      !Number.isFinite(deadline)) throw new Error("Invalid retention time");
  const summary: Summary = {state: "complete", ordinaryDeleted: 0,
    reviewDeleted: 0, locksRetired: 0, locksRetained: 0, failed: 0};
  if (Date.now() + 5000 >= deadline) {
    summary.state = "budget";
    return summary;
  }
  const lease = await claim(db, now);
  if (typeof lease === "string") {
    summary.state = lease;
    return summary;
  }
  try {
    for (const domain of ["ordinary", "review"] as const) {
      if (Date.now() >= deadline) {
        summary.state = "partial";
        return summary;
      }
      const result = await sweepReplay(db, lease, domain, now, deadline);
      if (!result.allowed) {
        summary.state = "partial";
        return summary;
      }
      if (domain === "ordinary") {
        summary.ordinaryDeleted = result.deleted;
        lease.cursors.ordinaryCursor = result.cursor;
      } else {
        summary.reviewDeleted = result.deleted;
        lease.cursors.reviewCursor = result.cursor;
      }
    }
    if (Date.now() >= deadline) {
      summary.state = "partial";
      return summary;
    }
    const rows = await page(db.collection("accountDeletionLocks")
      .where("completedAt", "<=",
        Timestamp.fromMillis(now - completedAccountLockRetentionMs))
      .orderBy("completedAt"), lease.cursors.lockCursor, lockLimit);
    let processed = 0;
    for (const row of rows.docs) {
      if (Date.now() >= deadline) {
        summary.state = "partial";
        return summary;
      }
      // Malformed ID is not a candidate, but must not block newer rows.
      if (row.id.length > 128 || /[/\\]/.test(row.id) ||
          row.id === "." || row.id === "..") {
        summary.locksRetained++;
        processed++;
        lease.cursors.lockCursor = nextCursor(row, "completedAt");
        continue;
      }
      // Metadata only; no Storage bytes. Transient lookup failures fail closed.
      const result = await retireCompletedAccountLock(db, auth, row.id, now, {
        allow: (tx) => canDelete(db, tx, lease, deadline),
        ownedImageExists: async (uid) => {
          for (const suffix of ["jpg", "jpeg", "png"]) {
            if (Date.now() >= deadline) throw new Error("Retention budget");
            if ((await bucket.file(
              "profileImages/" + uid + "." + suffix).exists())[0]) return true;
          }
          return false;
        },
      });
      if (result === "retired") summary.locksRetired++;
      else summary.locksRetained++;
      processed++;
      lease.cursors.lockCursor = nextCursor(row, "completedAt");
    }
    if (processed === rows.size && rows.size < lockLimit) {
      lease.cursors.lockCursor = null;
    }
  } catch {
    // Missing index, malformed candidate or transient API error stops this
    // attempt; no arbitrary fallback scan, no personal details in logging.
    summary.failed++;
    summary.state = "partial";
  } finally {
    try {
      await finish(db, lease);
    } catch {
      // Lease expires naturally; same-day attempts still suppressed.
      summary.failed++;
      summary.state = "partial";
    }
  }
  return summary;
}
