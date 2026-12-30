import {getAuth} from "firebase-admin/auth";
import {FieldValue, getFirestore, type Transaction, type DocumentSnapshot}
  from "firebase-admin/firestore";
import {getStorage} from "firebase-admin/storage";
import * as logger from "firebase-functions/logger";
import {HttpsError} from "firebase-functions/v2/https";
import {documentID, leaveRecord} from "./recordMembership";
import {
  requireAccountDomain, requireRecordRoster,
} from "./reviewBoundary";
import {preflightResultAuthorship, checkAuthorshipDomain, scrubResultAuthorship}
  from "./resultAuthorship";
import {retireSubscription} from "../subscriptions/replayRetention";
import {activeImageLease} from "./profileImageLease";

/**
 * 本人の決まった画像パスだけを削除する。文書内の URL、パス、
 * バケット名は一切信用しない。
 * @param {string} uid 退会者UID
 */
export async function deleteOwnedProfileImages(uid: string): Promise<void> {
  const bucket = getStorage().bucket();
  for (const suffix of ["jpg", "jpeg", "png"]) {
    await bucket.file("profileImages/" + documentID(uid) + "." + suffix)
      .delete({ignoreNotFound: true});
  }
}

/**
 * アカウント削除を再試行可能な状態遷移として実行する。
 * 先にサーバー専用ロックを確定し、参加・承認・変更を止める。
 * @param {string} uid 退会者UID
 * @param {boolean} qa Review domain
 */
export async function deleteUserDataAndAuth(
  uid: string, qa: boolean,
): Promise<void> {
  const db = getFirestore();
  const auth = getAuth();
  documentID(uid);
  const lock = db.collection("accountDeletionLocks").doc(uid);
  const imageLease = db.collection("profileImageUploadLocks").doc(uid);
  const pendingQuery = db.collectionGroup("pendingMembers")
    .where("memberID", "==", uid);

  await pendingQuery.limit(1).get();
  await preflightResultAuthorship(db, uid);

  // 先に全対象を読み、異なるドメインへの参照が一つでもあれば
  // ロックも含めた一切の変更を行わない。既存本番データは変更しない。
  await db.runTransaction(async (tx) => {
    await requireAccountDomain(tx, uid, qa);
    const current = await tx.get(lock);
    const lease = await tx.get(imageLease);
    if (activeImageLease(lease)) {
      throw new HttpsError("failed-precondition", "画像処理中です。再度お試しください。");
    }
    if (current.exists &&
        (qa ? current.get("reviewQA") !== true :
          current.get("reviewQA") === true)) {
      throw new HttpsError("permission-denied", "操作できません。");
    }
    const records = await tx.get(db.collection("gameRecords")
      .where("memberIDs", "array-contains", uid));
    const pending = await tx.get(pendingQuery);
    for (const record of records.docs) {
      await requireRecordRoster(tx, record, qa);
    }
    for (const request of pending.docs) {
      await checkPendingDomain(tx, request, uid, qa);
    }
    await checkAuthorshipDomain(db, tx, uid, qa);
    if (!current.exists) {
      tx.create(lock, {completed: false, ...(qa ? {reviewQA: true} : {})});
    }
    if (lease.exists) tx.delete(imageLease);
  });

  // ロック後には新規QA参加・承認ができない。古いクライアントの
  // 競合も考慮し、個別の書き込み直前に境界を再検証する。
  const records = await db.collection("gameRecords")
    .where("memberIDs", "array-contains", uid).get();
  for (const record of records.docs) {
    await leaveRecord(uid, record.id, qa);
  }

  const pending = await pendingQuery.get();
  for (const request of pending.docs) {
    const parts = request.ref.path.split("/");
    if (parts.length !== 4 || parts[0] !== "gameRecords" ||
        parts[2] !== "pendingMembers") continue;
    await db.runTransaction(async (tx) => {
      await requireAccountDomain(tx, uid, qa);
      const latest = await tx.get(request.ref);
      if (latest.exists) await checkPendingDomain(tx, latest, uid, qa);
      if (latest.exists && latest.id === uid &&
          latest.get("memberID") === uid) {
        tx.delete(request.ref);
      }
    });
  }

  await scrubResultAuthorship(db, uid, qa);

  // 画像・プロフィールの削除が失敗したらロックと Auth を残し、
  // 再試行を可能にする。データが残ったまま Auth を消さない。
  await deleteOwnedProfileImages(uid);
  // Retire the matching grant and remove raw purchase ownership mappings.
  // Minimal domain-scoped replay tombstones contain no UID or raw IDs.
  await db.runTransaction(async (tx) => {
    await requireAccountDomain(tx, uid, qa);
    const current = await tx.get(lock);
    if (!current.exists || (qa ? current.get("reviewQA") !== true :
      current.get("reviewQA") === true)) {
      throw new HttpsError("permission-denied", "操作できません。");
    }
    await retireSubscription(tx, uid, qa ? "review" : "ordinary", Date.now());
    tx.delete(db.collection("members").doc(uid));
  });
  try {
    await auth.deleteUser(uid);
  } catch (error) {
    if ((error as {code?: string}).code !== "auth/user-not-found") throw error;
  }
  // Stamp only when an existing in-progress lock is first completed.
  // Never reset the clock on retry or backfill a legacy completed lock.
  await db.runTransaction(async (tx) => {
    const current = await tx.get(lock);
    if (!current.exists || (qa ? current.get("reviewQA") !== true :
      current.get("reviewQA") === true)) {
      throw new HttpsError("failed-precondition", "削除状態が不正です。");
    }
    if (current.get("completed") === true) return;
    if (current.get("completed") !== false) {
      throw new HttpsError("failed-precondition", "削除状態が不正です。");
    }
    tx.update(lock, {completed: true, completedAt: FieldValue.serverTimestamp(),
      retirementVersion: 1});
  });
  logger.info("Account deleted completely");
}

/**
 * Only pendingMembers in the canonical path are cleanup candidates. A
 * mismatched legacy request is retained, but if its ID or memberID crosses
 * the QA boundary abort. Orphan requests are classified by immutable marker.
 * @param {Transaction} tx Transaction
 * @param {DocumentSnapshot} request Pending request
 * @param {string} uid Account UID
 * @param {boolean} qa Expected domain
 */
async function checkPendingDomain(
  tx: Transaction, request: DocumentSnapshot, uid: string, qa: boolean,
): Promise<void> {
  const parts = request.ref.path.split("/");
  if (parts.length !== 4 || parts[0] !== "gameRecords" ||
      parts[2] !== "pendingMembers") return;
  const db = getFirestore();
  await requireAccountDomain(tx, request.id, qa);
  await requireAccountDomain(tx, uid, qa);
  const parent = await tx.get(db.doc(`gameRecords/${parts[1]}`));
  if (parent.exists) {
    await requireRecordRoster(tx, parent, qa);
  } else {
    const marker = await tx.get(db.doc(`reviewQARecords/${parts[1]}`));
    if (marker.exists !== qa) {
      throw new HttpsError("permission-denied", "操作できません。");
    }
  }
}
