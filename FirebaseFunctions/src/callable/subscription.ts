//
//  subscription.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {onCall, HttpsError, type CallableRequest}
  from "firebase-functions/v2/https";
import {getAuth} from "firebase-admin/auth";
import {getFirestore} from "firebase-admin/firestore";
import {subscriptionDomainForIdentity, type SubscriptionDomain}
  from "../subscriptions/reviewSubscriptionScope";
import {ensureApp} from "../admin";
import {callableOptions as options} from "./options";
import {appleSecrets, officialAppleAdapter} from "../subscriptions/apple";
import {issueTokenCore, syncCore} from "../subscriptions/entitlements";

/** @param {CallableRequest} req Firebase callable request
 * @return {Promise<object>} verified UID and server-selected domain
 */
async function caller(req: CallableRequest):
  Promise<{uid: string; domain: SubscriptionDomain}> {
  if (!req.auth || req.auth.token.email_verified !== true) {
    throw new HttpsError("unauthenticated", "メール認証が必要です。");
  }
  ensureApp();
  const u = await getAuth().getUser(req.auth.uid);
  if (u.disabled || !u.emailVerified) {
    throw new HttpsError("permission-denied", "操作できません。");
  }
  const marker = await getFirestore().doc("reviewQAAccounts/" + req.auth.uid)
    .get();
  const domain = subscriptionDomainForIdentity(process.env.GCLOUD_PROJECT,
    process.env.MAHJONG_APPLE_REVIEW_ENABLED === "true",
    req.auth.token.reviewQA, u.customClaims?.reviewQA, marker.exists);
  const bridge = process.env.MAHJONG_REVIEW_BRIDGE_ENABLED === "true";
  if (!domain || (domain === "review") !== bridge) {
    throw new HttpsError("permission-denied", "操作できません。");
  }
  return {uid: req.auth.uid, domain};
}

/** Issue token only when official Apple configuration exists. */
export const issueSubscriptionAccountToken = onCall(
  {...options, concurrency: 4, secrets: appleSecrets}, async (req) => {
    const {uid, domain} = await caller(req);
    if (!req.data || typeof req.data !== "object" ||
        Array.isArray(req.data) || Object.keys(req.data).length) {
      throw new HttpsError("invalid-argument", "入力が不正です。");
    }
    try {
      officialAppleAdapter(domain); // config gate only; no network
      return {appAccountToken: await issueTokenCore(uid, domain)};
    } catch (err) {
      if (err instanceof HttpsError) throw err;
      throw new HttpsError("unavailable", "購入確認サービスを利用できません。");
    }
  });

/** StoreKit JWS sync/restore. No caller-supplied UID, token or status. */
export const syncSubscriptionTransaction = onCall(
  {...options, concurrency: 4, secrets: appleSecrets}, async (req) => {
    const {uid, domain} = await caller(req);
    const data = req.data;
    if (!data || typeof data !== "object" ||
        Object.keys(data).length !== 1 ||
        typeof data.signedTransactionInfo !== "string" ||
        data.signedTransactionInfo.length > 100000) {
      throw new HttpsError("invalid-argument", "購入情報が不正です。");
    }
    try {
      return await syncCore(uid, data.signedTransactionInfo,
        officialAppleAdapter(domain), domain);
    } catch (err) {
      if (err instanceof HttpsError) throw err;
      // Never emit raw JWS or API errors containing secret metadata.
      throw new HttpsError("unavailable", "購入情報を確認できません。");
    }
  });
