//
//  completedAccountLockRetirement.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {type Auth} from "firebase-admin/auth";
import {Timestamp, type DocumentSnapshot, type Firestore, type Transaction}
  from "firebase-admin/firestore";
import {documentID} from "./recordMembership";

export const completedAccountLockRetentionMs = 30 * 24 * 60 * 60 * 1000;
type Outcome = "retired" | "retained";
export type ScheduledRetirementGuard = {
  allow: (tx: Transaction) => Promise<boolean>;
  ownedImageExists: (uid: string) => Promise<boolean>;
};

/**
 * Only the current, explicitly completed ordinary lifecycle is eligible.
 * Legacy, malformed, future, QA, disabled or in-progress locks are retained.
 * @param {DocumentSnapshot} row Current lock
 * @param {number} now Trusted server wall clock
 * @return {boolean} eligible ordinary lock age
 */
function eligible(row: DocumentSnapshot, now: number): boolean {
  if (!row.exists) return false;
  const d = row.data();
  if (!d || Object.keys(d).some((key) => ![
    "completed", "completedAt", "retirementVersion", "reviewQA",
  ].includes(key))) return false;
  return d.completed === true && d.retirementVersion === 1 &&
    (d.reviewQA === undefined || d.reviewQA === false) &&
    d.completedAt instanceof Timestamp && d.completedAt.toMillis() > 0 &&
    d.completedAt.toMillis() <= now - completedAccountLockRetentionMs;
}

/**
 * Absence is only a typed Admin Auth user-not-found response.
 * @param {Auth} auth Firebase Admin Auth
 * @param {string} uid account ID
 * @return {boolean} Account is absent, not a transient API failure
 */
async function absent(auth: Auth, uid: string): Promise<boolean> {
  try {
    await auth.getUser(uid);
    return false;
  } catch (error) {
    if ((error as {code?: string}).code === "auth/user-not-found") return true;
    throw new Error("Account absence check failed");
  }
}

/**
 * Internal helper only, not scheduled or callable. Uses minimal existence
 * queries; new grants/records or an unsupported lifecycle retain the lock.
 * Auth and Firestore are not atomic across services. Never reuse deleted
 * UIDs through Admin import, createUser, or custom Auth while using this.
 * @param {Firestore} db Admin Firestore
 * @param {Auth} auth Admin Auth
 * @param {string} uid exact candidate UID
 * @param {number} now trusted invocation timestamp
 * @param {ScheduledRetirementGuard | undefined} guard scheduled policy, lease
 * and exact Storage existence recheck
 * @return {Promise<Outcome>} exact lock retirement result
 */
export async function retireCompletedAccountLock(
  db: Firestore, auth: Auth, uid: string, now: number,
  guard?: ScheduledRetirementGuard,
): Promise<Outcome> {
  documentID(uid);
  if (!Number.isSafeInteger(now) || now <= 0) {
    throw new Error("Invalid retirement time");
  }
  const lock = db.doc("accountDeletionLocks/" + uid);
  const candidate = await lock.get();
  const candidateUpdateTime = candidate.updateTime;
  if (!eligible(candidate, now) || !candidateUpdateTime ||
      !await absent(auth, uid)) return "retained";
  return db.runTransaction(async (tx) => {
    const latest = await tx.get(lock);
    if (!eligible(latest, now) || !latest.updateTime ||
        !latest.updateTime.isEqual(candidateUpdateTime)) return "retained";

    // Do not remove the lock if incomplete cleanup/contamination remains.
    const collections = ["members", "reviewQAAccounts",
      "subscriptionEntitlements", "reviewSubscriptionEntitlements",
      "subscriptionAccountTokens", "reviewSubscriptionAccountTokens",
      "profileImageUploadLocks", "inviteAttempts"];
    for (const name of collections) {
      if ((await tx.get(db.doc(name + "/" + uid))).exists) return "retained";
    }
    const records = db.collection("gameRecords");
    const queries = [
      records.where("memberIDs", "array-contains", uid),
      records.where("createdBy", "==", uid),
      records.where("deletingBy", "==", uid),
      db.collection("recordDeletionLocks").where("uid", "==", uid),
      db.collectionGroup("pendingMembers").where("memberID", "==", uid),
      db.collectionGroup("gameResults").where("createdBy", "==", uid),
      db.collectionGroup("gameRounds").where("createdBy", "==", uid),
      db.collection("subscriptionTokenOwners").where("uid", "==", uid),
      db.collection("reviewSubscriptionTokenOwners").where("uid", "==", uid),
      db.collection("subscriptionTransactionOwners").where("uid", "==", uid),
      db.collection("reviewSubscriptionTransactionOwners")
        .where("uid", "==", uid),
      db.collection("subscriptionStates/" + uid + "/chains"),
      db.collection("reviewSubscriptionStates/" + uid + "/chains"),
    ];
    for (const query of queries) {
      if (!(await tx.get(query.limit(1).select())).empty) return "retained";
    }
    // Re-check Auth as late as possible before the Firestore write. A
    // transaction retry repeats this check; any error rejects the operation.
    if (guard && await guard.ownedImageExists(uid)) return "retained";
    if (!await absent(auth, uid)) return "retained";
    // A concurrent legal hold/disable/lease change prevents the commit.
    if (guard && !await guard.allow(tx)) return "retained";
    tx.delete(lock);
    return "retired";
  }, guard ? {maxAttempts: 1} : undefined);
}
