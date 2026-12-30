//
//  profileImageLease.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {getFirestore, type DocumentSnapshot} from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {randomUUID} from "node:crypto";

// The function deadline is 60s. A lease lasts five minutes so a timeout
// does not let another image mutation or account deletion race a live upload.
const leaseMilliseconds = 5 * 60 * 1000;

/** @param {DocumentSnapshot} lease Server-only lease
 * @return {boolean} Active lease
 */
export function activeImageLease(lease: DocumentSnapshot): boolean {
  if (!lease.exists) return false;
  const until = lease.get("until");
  // Malformed server locks fail closed; operators must investigate, not clear.
  return typeof until !== "number" || !Number.isFinite(until) ||
    until > Date.now();
}

/** Execute one image mutation under a server-side account lease.
 * @param {string} uid caller UID
 * @param {Function} work operation
 * @return {Promise<T>} result
 * @template T
 */
export async function withProfileImageLease<T>(uid: string,
  work: (assertLease: () => Promise<void>,
    updateMember: (fields: FirebaseFirestore.UpdateData<
      FirebaseFirestore.DocumentData>) => Promise<void>) => Promise<T>,
): Promise<T> {
  const db = getFirestore();
  const leaseRef = db.doc(`profileImageUploadLocks/${uid}`);
  const deletionRef = db.doc(`accountDeletionLocks/${uid}`);
  const memberRef = db.doc(`members/${uid}`);
  const leaseID = randomUUID();
  await db.runTransaction(async (tx) => {
    const deletion = await tx.get(deletionRef);
    const lease = await tx.get(leaseRef);
    const member = await tx.get(memberRef);
    if (deletion.exists || !member.exists || activeImageLease(lease)) {
      throw new HttpsError("failed-precondition", "処理中です。再度お試しください。");
    }
    tx.set(leaseRef, {leaseID, until: Date.now() + leaseMilliseconds});
  });
  const check = async (fields?: FirebaseFirestore.UpdateData<
    FirebaseFirestore.DocumentData>) => db.runTransaction(async (tx) => {
    const deletion = await tx.get(deletionRef);
    const lease = await tx.get(leaseRef);
    const member = await tx.get(memberRef);
    if (deletion.exists || !member.exists || !activeImageLease(lease) ||
        lease.get("leaseID") !== leaseID) {
      throw new HttpsError("failed-precondition", "処理中です。再度お試しください。");
    }
    if (fields) tx.update(memberRef, fields);
  });
  try {
    return await work(() => check(), (fields) => check(fields));
  } finally {
    // A timed-out/crashed invocation retains only an expiring lease. An older
    // invocation cannot erase a renewed lease. Successful and failed normal
    // returns remove the lease. Never delete the permanent account tombstone.
    await db.runTransaction(async (tx) => {
      const current = await tx.get(leaseRef);
      if (current.get("leaseID") === leaseID) tx.delete(leaseRef);
    });
  }
}
