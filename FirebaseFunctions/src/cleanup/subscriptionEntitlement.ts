//
//  subscriptionEntitlement.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {getFirestore, Timestamp, type Transaction}
  from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {requireAccountDomain} from "./reviewBoundary";
import {subscriptionCollection, type SubscriptionDomain}
  from "../subscriptions/reviewSubscriptionScope";

const entitlementKeys = ["schemaVersion", "uid", "status", "validUntil",
  "verifiedAt"];

/**
 * Auth UID を単一のドキュメントIDとして検証する。呼出元は別途
 * Firebase Auth context と操作権限を検証すること。
 * @param {unknown} uid Firebase Auth UID
 * @return {boolean} 有効な単一UIDか
 */
function validUID(uid: unknown): uid is string {
  return typeof uid === "string" && uid.length > 0 && uid.length <= 128 &&
    !/[/\\]/.test(uid) && uid !== "." && uid !== "..";
}

/**
 * ミリ秒変換・丸めを避けて Timestamp を比較する。
 * @param {Timestamp} left 左辺
 * @param {Timestamp} right 右辺
 * @return {number} 比較結果
 */
function compareTime(left: Timestamp, right: Timestamp): number {
  return left.seconds === right.seconds ?
    left.nanoseconds - right.nanoseconds : left.seconds - right.seconds;
}

/**
 * サーバー専用 entitlement の値を保守的に検証する。これは Apple の
 * 署名・購入検証処理ではない。将来の信頼された収集処理からのみ
 * entitlement を付与/更新できるよう別途実装すること。
 * @param {unknown} data サーバー専用文書データ
 * @param {string} uid 認証済み利用者のUID
 * @param {Timestamp} now サーバーの現在時刻
 * @return {boolean} 有効な広告非表示契約か
 */
export function hasVerifiedAdFreeEntitlement(data: unknown, uid: string,
  now: Timestamp): boolean {
  if (!validUID(uid) || !(now instanceof Timestamp) ||
      typeof data !== "object" || data === null || Array.isArray(data)) {
    return false;
  }
  const row = data as Record<string, unknown>;
  const keys = Object.keys(row);
  if (keys.length !== entitlementKeys.length ||
      !entitlementKeys.every((key) => keys.includes(key)) ||
      row.schemaVersion !== 1 || row.uid !== uid ||
      (row.status !== "active" && row.status !== "grace") ||
      !(row.verifiedAt instanceof Timestamp) ||
      !(row.validUntil instanceof Timestamp)) {
    return false;
  }
  return compareTime(row.verifiedAt, new Timestamp(0, 0)) > 0 &&
    compareTime(row.verifiedAt, now) <= 0 &&
    compareTime(row.validUntil, now) > 0 &&
    compareTime(row.verifiedAt, row.validUntil) <= 0;
}

/**
 * 認証済みUIDに対する広告非表示専用 server-only entitlement を同一
 * transaction 内で読み、期限・状態・型不正・欠落をfail closedにする。
 * 記録管理その他の機能権限の判定には使わないこと。
 * @param {Transaction} tx Firestore transaction
 * @param {string} uid 認証済みUID
 * @param {SubscriptionDomain} domain trusted scope
 */
export async function requireVerifiedAdFreeEntitlement(tx: Transaction,
  uid: string, domain: SubscriptionDomain = "ordinary"): Promise<void> {
  const deny = () => new HttpsError("failed-precondition",
    "広告非表示契約を確認できません。");
  if (!validUID(uid)) throw deny();
  await requireAccountDomain(tx, uid, domain === "review");
  // During the bridge ordinary paid ad-free grants remain disabled.
  const bridge = process.env.MAHJONG_REVIEW_BRIDGE_ENABLED === "true";
  if ((domain === "review") !== bridge) throw deny();
  const snapshot = await tx.get(getFirestore()
    .collection(subscriptionCollection(domain, "Entitlements")).doc(uid));
  // transaction retryごと、かつサーバー読み取り後の時刻で再検証する。
  if (!hasVerifiedAdFreeEntitlement(snapshot.data(), uid, Timestamp.now())) {
    throw deny();
  }
}
