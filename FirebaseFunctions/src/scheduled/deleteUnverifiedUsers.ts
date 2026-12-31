import {setGlobalOptions} from "firebase-functions/v2/options";
import {onSchedule} from "firebase-functions/v2/scheduler";
import * as logger from "firebase-functions/logger";
import {getAuth, type Auth, type UserRecord} from "firebase-admin/auth";
import {FieldPath, getFirestore, type Firestore}
  from "firebase-admin/firestore";
import {getStorage} from "firebase-admin/storage";
import {ensureApp} from "../admin";
import {runRetentionMaintenance} from "./retentionMaintenance";

setGlobalOptions({maxInstances: 1, region: "asia-northeast2"});

const thresholdMs = 60 * 60 * 1000;
type Bucket = ReturnType<ReturnType<typeof getStorage>["bucket"]>;

type SweepStats = {
  candidates: number;
  deleted: number;
  retained: number;
  failed: number;
};

/**
 * 既存のメール/パスワード仮登録だけを対象にする。別認証や
 * 不明な作成日時、削除済み等は対象外。
 * @param {UserRecord} user 現在の認証情報
 * @param {number} cutoff 作成時刻の境界
 * @return {boolean} 仮登録の条件を満たすか
 */
function eligible(user: UserRecord, cutoff: number): boolean {
  const createdAtMs = Date.parse(user.metadata.creationTime || "");
  return Number.isFinite(createdAtMs) && createdAtMs < cutoff &&
    !user.disabled && !user.emailVerified && !!user.email &&
    user.providerData.length === 1 &&
    user.providerData[0].providerId === "password" &&
    !!user.uid && !/[/\\]/.test(user.uid) &&
    user.uid !== "." && user.uid !== ".." &&
    !user.customClaims?.reviewQA;
}

/**
 * 既存データの有無だけを確認する。プロフィール・所属・申請等の
 * 本文も画像本体も取得しない。旧版に関連データがあれば、Authだけを
 * 削除して孤児化させない。どの読み取り失敗も削除を停止させる。
 * @param {Firestore} db Firestore
 * @param {Bucket} bucket Storage bucket
 * @param {string} uid 対象UID
 * @return {Promise<boolean>} 既知の何らかの関連データがあるか
 */
async function hasAppData(db: Firestore, bucket: Bucket,
  uid: string): Promise<boolean> {
  for (const collection of ["members", "reviewQAAccounts",
    "accountDeletionLocks", "inviteAttempts", "profileImageUploadLocks"]) {
    const found = await db.collection(collection)
      .where(FieldPath.documentId(), "==", uid).limit(1).select().get();
    if (!found.empty) return true;
  }
  const records = db.collection("gameRecords");
  for (const query of [records.where("memberIDs", "array-contains", uid),
    records.where("createdBy", "==", uid),
    records.where("deletingBy", "==", uid),
    db.collectionGroup("pendingMembers").where("memberID", "==", uid)]) {
    if (!(await query.limit(1).select().get()).empty) return true;
  }
  for (const suffix of ["jpg", "jpeg", "png"]) {
    const file = bucket.file(`profileImages/${uid}.${suffix}`);
    const [exists] = await file.exists();
    if (exists) return true;
  }
  return false;
}

/**
 * 仮登録のAuthだけを削除する。Firestore/Storageの書き込み・削除はしない。
 * 最新Authの再確認後もconditional deleteではないため、最後の短い競合窓
 * （直後の認証完了等）は残る。旧データの全ての任意参照も証明できない。
 * @param {number} now 実行基準時刻
 * @param {Auth} auth Auth
 * @param {Firestore} db Firestore
 * @param {Bucket} bucket Storage bucket
 * @return {Promise<SweepStats>} 個人情報を含まない件数のみ
 */
export async function sweepUnverifiedUsers(now: number, auth: Auth,
  db: Firestore, bucket: Bucket): Promise<SweepStats> {
  if (!Number.isFinite(now)) throw new Error("Invalid cleanup time");
  const cutoff = now - thresholdMs;
  const stats = {candidates: 0, deleted: 0, retained: 0, failed: 0};
  let nextPageToken: string | undefined;
  do {
    // 一覧取得失敗はUID等を含む例外をログに露出させず、run失敗として扱う。
    let result;
    try {
      result = await auth.listUsers(1000, nextPageToken);
    } catch {
      throw new Error("Unverified account listing failed");
    }
    for (const stale of result.users) {
      if (!eligible(stale, cutoff)) continue;
      stats.candidates++;
      try {
        const current = await auth.getUser(stale.uid);
        if (!eligible(current, cutoff) ||
            await hasAppData(db, bucket, stale.uid)) {
          stats.retained++;
          continue;
        }
        // 関連データの確認中に本人が認証した場合も最新状態で拒否。
        const latest = await auth.getUser(stale.uid);
        if (!eligible(latest, cutoff) ||
            current.metadata.creationTime !== latest.metadata.creationTime) {
          stats.retained++;
          continue;
        }
        await auth.deleteUser(stale.uid);
        stats.deleted++;
      } catch (error) {
        // 一人でも読み取り/削除エラーがあれば、その人の再試行を可能にする。
        if ((error as {code?: string}).code === "auth/user-not-found") {
          stats.retained++;
        } else {
          stats.failed++;
        }
      }
    }
    nextPageToken = result.pageToken;
  } while (nextPageToken);
  return stats;
}

/**
 * 60分ごと。作成から1時間以上のメール未認証仮登録を保守的に清掃。
 */
export const deleteUnverifiedUsers = onSchedule({
  schedule: "every 60 minutes",
  timeZone: "Asia/Tokyo",
}, async () => {
  const invocationStarted = Date.now();
  ensureApp();
  const stats = await sweepUnverifiedUsers(Date.now(), getAuth(),
    getFirestore(), getStorage().bucket());
  logger.info("Unverified signup cleanup summary", stats);
  // 個々の削除失敗は成功扱いにしない。次の定期実行でも再判定する。
  if (stats.failed > 0) throw new Error("Unverified signup cleanup incomplete");
  // Do not delay or change the original hourly outcome. Optional retention
  // is default disabled, runs once/day and only inside a limited budget.
  try {
    const summary = await runRetentionMaintenance(Date.now(),
      invocationStarted + 40_000, getAuth(), getFirestore(),
      getStorage().bucket());
    if (summary.state === "complete" || summary.state === "partial") {
      logger.info("Retention maintenance summary", summary);
    }
  } catch {
    logger.warn("Retention maintenance attempt failed");
  }
});
