//
//  recordMembership.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {FieldValue, getFirestore} from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {requirePaidOwnerEntitlement} from "./subscriptionEntitlement";
import {requireAccountDomain, requireRecordRoster}
  from "./reviewBoundary";

type MembershipAction = "approve" | "reject" | "remove";

/**
 * Firestore の単一ドキュメント ID に制限する。
 * @param {unknown} value 呼び出しパラメータ
 * @return {string} 検証済み ID
 */
export function documentID(value: unknown): string {
  if (typeof value !== "string" || value.length < 1 ||
      value.length > 128 || /[/\\]/.test(value) ||
      value === "." || value === "..") {
    throw new HttpsError("invalid-argument", "ID が不正です。");
  }
  return value;
}

/**
 * 最新のメンバーを検証し、破損データを削除しない。
 * @param {unknown} value 保存済み参加者一覧
 * @return {string[]} メンバー
 */
function readMembers(value: unknown): string[] {
  if (!Array.isArray(value) || !value.length ||
      value.some((v: unknown) => typeof v !== "string" || !v) ||
      new Set(value).size !== value.length) {
    throw new HttpsError("failed-precondition", "参加者情報が不正です。");
  }
  return value as string[];
}

/**
 * 参加承認・却下・強制退会を管理者だけに許可する。
 * @param {string} uid 呼び出し元の認証UID
 * @param {string} recordID 対局記録ID
 * @param {string} targetUID 対象UID
 * @param {MembershipAction} action 操作
 * @param {boolean} qa Review domain
 */
export async function manageRecordMember(
  uid: string, recordID: string, targetUID: string, action: MembershipAction,
  qa = false,
): Promise<void> {
  const db = getFirestore();
  const ref = db.collection("gameRecords").doc(documentID(recordID));
  const pending = ref.collection("pendingMembers").doc(documentID(targetUID));
  const callerLock = db.collection("accountDeletionLocks").doc(documentID(uid));
  const targetLock = db.collection("accountDeletionLocks").doc(targetUID);
  const recordLock = db.collection("recordDeletionLocks").doc(recordID);

  await db.runTransaction(async (tx) => {
    const [current, caller, target, lock, request] = await tx.getAll(
      ref, callerLock, targetLock, recordLock, pending,
    );
    await requireAccountDomain(tx, uid, qa);
    await requireAccountDomain(tx, targetUID, qa);
    if (caller.exists || lock.exists || !current.exists ||
        current.get("deletingBy") != null) {
      throw new HttpsError("failed-precondition", "削除中のため操作できません。");
    }
    const members = await requireRecordRoster(tx, current, qa);
    if (current.get("createdBy") !== uid || !members.includes(uid)) {
      throw new HttpsError("permission-denied", "管理者のみ操作できます。");
    }
    if (targetUID === uid) {
      throw new HttpsError("invalid-argument", "自分には操作できません。");
    }
    // 安全のため拒否・強制退会は失効した管理者にも許可する。
    // 新規メンバーの承認だけは最新の有料状態を同じtransactionで確認。
    if (action === "approve") {
      await requirePaidOwnerEntitlement(tx, uid, qa ? "review" : "ordinary");
    }
    if (action === "remove") {
      if (members.includes(targetUID)) {
        tx.update(ref, {
          memberIDs: members.filter((m) => m !== targetUID),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    } else {
      if (!request.exists) {
        if (action === "approve" && !members.includes(targetUID)) {
          throw new HttpsError("failed-precondition", "参加申請がありません。");
        }
        return;
      }
      if (request.get("memberID") !== targetUID) {
        throw new HttpsError("failed-precondition", "参加申請が不正です。");
      }
      if (action === "approve") {
        if (target.exists) {
          throw new HttpsError("failed-precondition", "退会済みのユーザーです。");
        }
        if (!members.includes(targetUID)) {
          tx.update(ref, {
            memberIDs: [...members, targetUID],
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
      }
      tx.delete(pending);
    }
  });
}

/**
 * 退会を最新の所属状態で判定する。最後の一人なら先にロックし、
 * 親・子への書き込みをルールで停止してから削除する。
 * @param {string} uid 退会者の認証UID
 * @param {string} recordID 対局記録ID
 * @param {boolean} qa Review domain
 */
export async function leaveRecord(
  uid: string, recordID: string, qa = false,
): Promise<void> {
  const db = getFirestore();
  const ref = db.collection("gameRecords").doc(documentID(recordID));
  const lock = db.collection("recordDeletionLocks").doc(recordID);
  const shouldDelete = await db.runTransaction(async (tx) => {
    const [latest, locked] = await tx.getAll(ref, lock);
    await requireAccountDomain(tx, uid, qa);
    if (latest.exists) await requireRecordRoster(tx, latest, qa);
    if (locked.exists) {
      // 途中で通信が切れても、元の最終退会者だけが再試行できる。
      if (locked.get("uid") !== uid ||
          (qa ? locked.get("reviewQA") !== true :
            locked.get("reviewQA") === true)) {
        throw new HttpsError("permission-denied", "削除できません。");
      }
      if (!latest.exists) return false;
      if (latest.get("deletingBy") !== uid) {
        throw new HttpsError(
          "failed-precondition", "削除状態が不正です。",
        );
      }
      return true;
    }
    if (!latest.exists) {
      if (qa) throw new HttpsError("permission-denied", "操作できません。");
      return false;
    }

    const members = readMembers(latest.get("memberIDs"));
    if (!members.includes(uid)) {
      if (qa) throw new HttpsError("permission-denied", "操作できません。");
      return false;
    }
    if (!members.includes(latest.get("createdBy"))) {
      throw new HttpsError("failed-precondition", "管理者情報が不正です。");
    }
    const remaining = members.filter((m) => m !== uid);
    if (remaining.length) {
      let successor = latest.get("createdBy");
      if (successor === uid) {
        // 所有権の引継ぎは課金状態で制限しない。退会ロックを
        // 同一transactionで確認し、退会処理中のユーザーは選ばない。
        successor = undefined;
        for (const candidate of remaining) {
          const candidateLock = await tx.get(
            db.collection("accountDeletionLocks").doc(documentID(candidate)));
          if (!candidateLock.exists) {
            successor = candidate;
            break;
          }
        }
        // 他メンバーも全員退会中の場合は親/子を壊さず再試行。
        // 非管理者の本人退出はこの条件を通らず、残存者を減らせる。
        if (!successor) {
          throw new HttpsError("failed-precondition",
            "引き継ぎ可能なメンバーがいません。時間をおいて再度お試しください。");
        }
      }
      tx.update(ref, {
        memberIDs: remaining,
        createdBy: successor,
        updatedAt: FieldValue.serverTimestamp(),
      });
      return false;
    }
    // 親は最後まで残し、失敗時も所属クエリから再発見できる。
    tx.create(lock, {uid, ...(qa ? {reviewQA: true} : {})});
    tx.update(ref, {deletingBy: uid});
    return true;
  });
  if (!shouldDelete) return;

  // 子孫だけを先に再帰削除する。親が途中で消えることを避け、
  // 失敗時のロックと再試行経路を維持する。未知の子コレクションも対象。
  for (const child of await ref.listCollections()) {
    await db.runTransaction(async (tx) => {
      const [latest, currentLock] = await tx.getAll(ref, lock);
      await requireAccountDomain(tx, uid, qa);
      const members = await requireRecordRoster(tx, latest, qa);
      if (!currentLock.exists || currentLock.get("uid") !== uid ||
          (qa ? currentLock.get("reviewQA") !== true :
            currentLock.get("reviewQA") === true) ||
          latest.get("deletingBy") !== uid ||
          members.length !== 1 || members[0] !== uid) {
        throw new HttpsError("failed-precondition", "削除状態が不正です。");
      }
    });
    await db.recursiveDelete(child);
  }
  await db.runTransaction(async (tx) => {
    const [latest, locked] = await tx.getAll(ref, lock);
    if (!latest.exists) return;
    await requireAccountDomain(tx, uid, qa);
    const members = await requireRecordRoster(tx, latest, qa);
    if (!locked.exists || locked.get("uid") !== uid ||
        (qa ? locked.get("reviewQA") !== true :
          locked.get("reviewQA") === true) ||
        latest.get("deletingBy") !== uid ||
        members.length !== 1 || members[0] !== uid) {
      throw new HttpsError("failed-precondition", "削除状態が不正です。");
    }
    tx.delete(ref);
    tx.update(lock, {completed: true});
  });
}
