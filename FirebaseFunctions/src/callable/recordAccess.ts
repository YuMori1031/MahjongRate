//
//  recordAccess.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {createHash, randomInt} from "node:crypto";
import {getFirestore, FieldValue, Timestamp} from "firebase-admin/firestore";
import {getStorage} from "firebase-admin/storage";
import {onCall, HttpsError}
  from "firebase-functions/v2/https";
import {ensureApp} from "../admin";
import {callableOptions as options} from "./options";
import {canonicalProfilePath, readProfileImage} from "./profileImage";
import {mutateOwnProfileImage} from "./profileImageMutation";
import {validAvatarID} from "./fixedAvatar";
import {activeImageLease} from "../cleanup/profileImageLease";
import {requirePaidOwnerEntitlement} from "../cleanup/subscriptionEntitlement";
import {requestReviewRecordIdentity, requireAccountDomain,
  requireRecordDomain, requireRecordRoster} from "../cleanup/reviewBoundary";

const alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

/**
 * @param {unknown} value Document ID
 * @return {string} Validated ID
 */
function documentID(value: unknown): string {
  if (typeof value !== "string" || !value.length || value.length > 150 ||
      /[/\\]/.test(value) || value === "." || value === "..") {
    throw new HttpsError("invalid-argument", "IDが不正です。");
  }
  return value;
}

/**
 * @param {FirebaseFirestore.DocumentData | undefined} data Record
 * @return {boolean} Not being deleted
 */
function activeRecord(
  data: FirebaseFirestore.DocumentData | undefined,
): boolean {
  return !!data && !("deletingBy" in data);
}

/** @return {string} Random invite code */
function makeCode(): string {
  return Array.from({length: 8},
    () => alphabet[randomInt(alphabet.length)]).join("");
}

/** 新規記録と招待コードの確保をサーバー側の単一 transaction で行う。 */
export const createGameRecord = onCall(options, async (req) => {
  const {uid, qa} = requestReviewRecordIdentity(req);
  ensureApp();
  const db = getFirestore();
  const title = typeof req.data?.title === "string" ?
    req.data.title.trim() : "";
  const description = typeof req.data?.description === "string" ?
    req.data.description.trim() : "";
  const date = req.data?.date;
  const requestID = req.data?.requestID;
  if (!title || title.length > 200 || description.length > 2000 ||
      typeof date !== "number" || !Number.isFinite(date) ||
      date < 0 || date > 4102444800000 ||
      typeof requestID !== "string" || !/^[a-f0-9-]{36}$/i.test(requestID)) {
    throw new HttpsError("invalid-argument", "記録の入力内容が不正です。");
  }

  const id = createHash("sha256")
    .update(uid + ":" + requestID.toLowerCase()).digest("hex");
  const ref = db.collection("gameRecords").doc(id);
  for (let attempt = 0; attempt < 10; attempt++) {
    const code = makeCode();
    const outcome = await db.runTransaction(async (tx) => {
      await requireAccountDomain(tx, uid, qa);
      const lock = await tx.get(db.doc(`accountDeletionLocks/${uid}`));
      const recordLock = await tx.get(db.doc(`recordDeletionLocks/${id}`));
      const current = await tx.get(ref);
      const marker = await tx.get(db.doc(`reviewQARecords/${id}`));
      if (lock.exists || recordLock.exists) return "locked";
      if (current.exists) {
        await requireRecordRoster(tx, current, qa);
        return current.get("createdBy") === uid &&
          activeRecord(current.data()) ? "exists" : "locked";
      }
      if (marker.exists) return "locked";
      // 同じ作成要求の応答再取得は無料でも可能。新規作成のみ購読を確認。
      await requirePaidOwnerEntitlement(tx, uid, qa ? "review" : "ordinary");
      // 旧データも含め、同じ招待コードを新規発行しない。
      const codeRef = db.collection(qa ? "reviewQAInviteCodeReservations" :
        "inviteCodeReservations").doc(code);
      const otherCode = db.collection(qa ? "inviteCodeReservations" :
        "reviewQAInviteCodeReservations").doc(code);
      const reservation = await tx.get(codeRef);
      const otherReservation = await tx.get(otherCode);
      const matches = await tx.get(db.collection("gameRecords")
        .where("inviteCode", "==", code).limit(1));
      const mine = await tx.get(db.collection("gameRecords")
        .where("memberIDs", "array-contains", uid).limit(50));
      for (const row of mine.docs) await requireRecordDomain(tx, row, qa);
      if (reservation.exists || otherReservation.exists || !matches.empty) {
        return "collision";
      }
      if (mine.size >= 50) return "limit";
      tx.create(codeRef, {recordID: id});
      if (qa) tx.create(marker.ref, {});
      tx.create(ref, {
        reviewQA: qa,
        title, ...(description ? {description} : {}),
        date: Timestamp.fromMillis(date), createdBy: uid, memberIDs: [uid],
        inviteCode: code, updatedAt: FieldValue.serverTimestamp(),
      });
      return "created";
    });
    if (outcome === "created" || outcome === "exists") return {ok: true, id};
    if (outcome === "locked") {
      throw new HttpsError("failed-precondition", "削除中のため作成できません。");
    }
    if (outcome === "limit") {
      throw new HttpsError("resource-exhausted", "記録の上限です。");
    }
  }
  throw new HttpsError("aborted", "招待コードを確保できませんでした。");
});

/** 申請者に記録本文や所属情報を返さず、コードから参加申請だけを作成する。 */
export const requestGameRecordJoin = onCall(options, async (req) => {
  const {uid, qa} = requestReviewRecordIdentity(req);
  ensureApp();
  const db = getFirestore();
  const code = typeof req.data?.code === "string" ? req.data.code.trim() : "";
  if (!/^[A-Z2-9]{8}$/.test(code)) {
    throw new HttpsError("not-found", "招待コードが見つかりません。");
  }
  const outcome = await db.runTransaction(async (tx) => {
    await requireAccountDomain(tx, uid, qa);
    const lock = await tx.get(db.doc(`accountDeletionLocks/${uid}`));
    if (lock.exists) return "locked";
    const limitRef = db.doc(`inviteAttempts/${uid}`);
    const limit = await tx.get(limitRef);
    const now = Date.now();
    const previous = limit.data();
    const start = typeof previous?.start === "number" ? previous.start : 0;
    const count = now - start < 60 * 60 * 1000 ?
      Number(previous?.count ?? 0) : 0;
    if (count >= 30) return "limited";
    const byCode = db.collection("gameRecords").where("inviteCode", "==", code);
    const matches = await tx.get(qa ?
      byCode.where("reviewQA", "==", true).limit(2) : byCode.limit(2));
    // 旧データのコード重複も誤った記録に申請せず安全側に倒す。
    if (matches.size !== 1 || !activeRecord(matches.docs[0]?.data())) {
      tx.set(limitRef, {start: count ? start : now, count: count + 1});
      return "missing";
    }
    const record = matches.docs[0];
    try {
      await requireRecordRoster(tx, record, qa);
    } catch (err) {
      if (!(err instanceof HttpsError)) throw err;
      return "missing";
    }
    const pendingRef = record.ref.collection("pendingMembers").doc(uid);
    const pending = await tx.get(pendingRef);
    if (!Array.isArray(record.get("memberIDs"))) return "locked";
    if (record.get("memberIDs").includes(uid) || pending.exists) return "ok";
    tx.set(limitRef, {start: count ? start : now, count: count + 1});
    tx.create(pendingRef, {memberID: uid,
      requestedAt: FieldValue.serverTimestamp()});
    return "ok";
  });
  if (outcome === "limited") {
    throw new HttpsError("resource-exhausted", "時間をおいて再度お試しください。");
  }
  if (outcome === "locked") {
    throw new HttpsError("failed-precondition", "申請できません。");
  }
  if (outcome === "missing") {
    throw new HttpsError("not-found", "招待コードが見つかりません。");
  }
  return {ok: true};
});

/** 記録のメンバー（管理者なら参加申請者も）の表示名・画像だけを返す。 */
export const getGameRecordMemberProfiles = onCall(
  // バイト返却リクエストを含むため一時メモリを制限する。
  {...options, concurrency: 4}, async (req) => {
    if (req.data?.operation !== undefined) {
      // Ordinary mutation is disabled during review. QA may only choose the
      // fixed avatar, never upload/clear into arbitrary legacy photo paths.
      const {uid, qa} = requestReviewRecordIdentity(req);
      if (!qa) return mutateOwnProfileImage(uid, req.data);
      const input = req.data;
      const avatarID = validAvatarID(input?.avatarID);
      if (input?.operation !== "setOwnAvatar" || !avatarID ||
          Object.keys(input).length !== 2) {
        throw new HttpsError("permission-denied", "操作できません。");
      }
      ensureApp();
      const db = getFirestore();
      await db.runTransaction(async (tx) => {
        await requireAccountDomain(tx, uid, true);
        const lock = await tx.get(db.doc(`accountDeletionLocks/${uid}`));
        const member = await tx.get(db.doc(`members/${uid}`));
        if (lock.exists || !member.exists) {
          throw new HttpsError("permission-denied", "操作できません。");
        }
        tx.update(member.ref, {avatarID});
      });
      return {ok: true, avatarID};
    }
    const {uid, qa} = requestReviewRecordIdentity(req, true);
    const app = ensureApp();
    const db = getFirestore();
    const recordID = documentID(req.data?.recordID);
    const requestedID = req.data?.memberID === undefined ? undefined :
      documentID(req.data.memberID);
    const bucket = app.options.storageBucket;
    const authorizedProfiles = async () => db.runTransaction(async (tx) => {
      await requireAccountDomain(tx, uid, qa);
      const lock = await tx.get(db.doc(`accountDeletionLocks/${uid}`));
      const record = await tx.get(db.doc(`gameRecords/${recordID}`));
      const data = record.data();
      if (lock.exists || !data || !activeRecord(data) ||
          !Array.isArray(data.memberIDs) || !data.memberIDs.includes(uid)) {
        throw new HttpsError("permission-denied", "所属している記録のみ閲覧できます。");
      }
      const ids = new Set(await requireRecordRoster(tx, record, qa));
      if (data.createdBy === uid) {
        const pending = await tx.get(record.ref.collection("pendingMembers"));
        for (const doc of pending.docs) {
          if (doc.id === doc.get("memberID")) ids.add(doc.id);
        }
      }
      if (requestedID !== undefined && !ids.has(requestedID)) {
        throw new HttpsError("permission-denied", "閲覧できない画像です。");
      }
      const profiles = [];
      for (const id of requestedID === undefined ? ids : [requestedID]) {
        // 退会処理中の画像・プロフィールはクライアントへ渡さない。
        const targetLock = await tx.get(db.doc(`accountDeletionLocks/${id}`));
        if (targetLock.exists) continue;
        if (requestedID !== undefined) {
          const lease = await tx.get(db.doc(`profileImageUploadLocks/${id}`));
          if (activeImageLease(lease)) continue;
        }
        const member = await tx.get(db.collection("members").doc(id));
        const name = member.get("name");
        const avatarID = validAvatarID(member.get("avatarID"));
        const iconPath = !qa && !avatarID && bucket && canonicalProfilePath(
          id, bucket, member.get("iconPath"), member.get("iconURL"));
        profiles.push({id,
          name: typeof name === "string" && name ? name : "ユーザー",
          ...(avatarID ? {avatarID} : {}),
          ...(iconPath ? {iconPath} : {})});
      }
      return profiles;
    });
    const profiles = await authorizedProfiles();
    if (requestedID === undefined) return {profiles};
    const iconPath = profiles[0]?.iconPath;
    if (!iconPath || !bucket) return {};
    const image = await readProfileImage(
      getStorage(app).bucket(bucket), iconPath);
    // ダウンロード中に脱退・削除・画像更新された場合は結果を破棄する。
    const rechecked = await authorizedProfiles();
    if (rechecked[0]?.iconPath !== iconPath) return {};
    return image ?? {};
  });
