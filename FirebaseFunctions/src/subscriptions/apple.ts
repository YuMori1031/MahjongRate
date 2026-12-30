//
//  apple.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {readFileSync} from "node:fs";
import {join} from "node:path";
import {createPrivateKey} from "node:crypto";
import {AppStoreServerAPIClient, Environment, SignedDataVerifier, Status}
  from "@apple/app-store-server-library";
import {type JWSTransactionDecodedPayload, type JWSRenewalInfoDecodedPayload}
  from "@apple/app-store-server-library";
import {ensureApp} from "../admin";
import {defineSecret} from "firebase-functions/params";
import {configuredAppleEnvironment, type SubscriptionDomain}
  from "./reviewSubscriptionScope";

// Binding only. Credential creation is a separate authorized deployment step.
export const appleSecrets = [defineSecret("MAHJONG_APPLE_PRIVATE_KEY")];

export type AppleEnvironment = "Production" | "Sandbox";
export type SubscriptionStatus =
  "active" | "grace" | "expired" | "billingRetry" | "revoked";
export const products = [
  "dev.yumori.MahjongRate.subscription.monthly",
  "dev.yumori.MahjongRate.subscription.yearly",
] as const;
const bundleId = "dev.yumori.MahjongRate";
const appAppleId = 6757226979;
export type VerifiedTransaction = {
  environment: AppleEnvironment;
  originalTransactionId: string;
  appAccountToken: string;
  productID: string;
  signedAtMillis: number;
};
export type VerifiedSubscription = VerifiedTransaction & {
  status: SubscriptionStatus;
  validUntilMillis: number;
  refreshStartedMillis: number;
};
export type VerifiedNotification = {
  notificationUUID: string;
  notificationType: string;
  environment: AppleEnvironment;
  originalTransactionId?: string;
  minimumSignedMillis?: number;
};
export type AppleAdapter = {
  verifyTransaction: (jws: string) => Promise<VerifiedTransaction>;
  latestSubscription: (id: string) => Promise<VerifiedSubscription>;
  verifyNotification: (jws: string) => Promise<VerifiedNotification>;
};

/** @param {unknown} value candidate identifier
 * @return {boolean} Valid Apple transaction identifier
 */
export function validOriginalID(value: unknown): value is string {
  return typeof value === "string" && /^[0-9]{1,64}$/.test(value);
}
/** @param {unknown} value UUID
 * @return {boolean} canonical UUID
 */
export function validToken(value: unknown): value is string {
  return typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
      .test(value);
}
/** @param {unknown} value timestamp
 * @return {boolean} Safe timestamp in milliseconds
 */
function validMillis(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}
/** @param {unknown} value Product ID
 * @return {boolean} Exact product allowlist
 */
function validProduct(value: unknown): value is string {
  return typeof value === "string" &&
    (products as readonly string[]).includes(value);
}
/** @param {string} jws untrusted compact JWS
 * @return {string} bounded compact JWS
 */
function boundedJWS(jws: string): string {
  if (typeof jws !== "string" || jws.length > 100000 ||
      !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(jws)) {
    throw new Error("malformed Apple data");
  }
  return jws;
}

/** Normalize only fields passed through official cryptographic verification.
 * @param {JWSTransactionDecodedPayload} tx verified transaction
 * @param {AppleEnvironment} environment expected environment
 * @return {VerifiedTransaction} bounded identity
 */
export function normalizeVerifiedTransaction(
  tx: JWSTransactionDecodedPayload, environment: AppleEnvironment,
): VerifiedTransaction {
  if (tx.environment !== environment || tx.bundleId !== bundleId ||
      !validOriginalID(tx.originalTransactionId) ||
      !validToken(tx.appAccountToken) || !validProduct(tx.productId) ||
      tx.type !== "Auto-Renewable Subscription" ||
      tx.inAppOwnershipType !== "PURCHASED" || !validMillis(tx.signedDate)) {
    throw new Error("unsupported Apple transaction");
  }
  return {environment, originalTransactionId: tx.originalTransactionId,
    appAccountToken: tx.appAccountToken.toLowerCase(),
    productID: tx.productId, signedAtMillis: tx.signedDate};
}

/** Map authoritative API status and verified nested Apple JWS fields.
 * @param {JWSTransactionDecodedPayload} tx signed transaction
 * @param {JWSRenewalInfoDecodedPayload | undefined} renewal signed renewal
 * @param {number} status authoritative status
 * @param {AppleEnvironment} environment expected
 * @param {number} refreshStartedMillis server refresh start
 * @return {VerifiedSubscription} exact subscription state
 */
export function normalizeVerifiedStatus(tx: JWSTransactionDecodedPayload,
  renewal: JWSRenewalInfoDecodedPayload | undefined, status: number,
  environment: AppleEnvironment,
  refreshStartedMillis: number,
): VerifiedSubscription {
  const base = normalizeVerifiedTransaction(tx, environment);
  if (!validMillis(refreshStartedMillis) || !validMillis(tx.expiresDate)) {
    throw new Error("invalid Apple timestamps");
  }
  if (renewal && (renewal.environment !== environment ||
      renewal.originalTransactionId !== base.originalTransactionId ||
      !validProduct(renewal.productId) || !validMillis(renewal.signedDate) ||
      (renewal.appAccountToken !== undefined &&
        (!validToken(renewal.appAccountToken) ||
          renewal.appAccountToken.toLowerCase() !== base.appAccountToken)))) {
    throw new Error("unmatched Apple renewal");
  }
  let result: SubscriptionStatus;
  let validUntilMillis = tx.expiresDate;
  if (tx.revocationDate !== undefined || status === Status.REVOKED) {
    result = "revoked";
  } else if (status === Status.ACTIVE) result = "active";
  else if (status === Status.EXPIRED) result = "expired";
  else if (status === Status.BILLING_RETRY) result = "billingRetry";
  else if (status === Status.BILLING_GRACE_PERIOD &&
      renewal && validMillis(renewal.gracePeriodExpiresDate)) {
    result = "grace";
    validUntilMillis = renewal.gracePeriodExpiresDate;
  } else throw new Error("unknown Apple subscription status");
  return {...base, status: result, validUntilMillis, refreshStartedMillis,
    signedAtMillis: Math.max(base.signedAtMillis, renewal?.signedDate ?? 0)};
}

/** Production endpoints instantiate only this official adapter, never a test
 * implementation. No local or emulator environment bypass. API key is secret.
 * @param {SubscriptionDomain} domain server-authorized domain
 * @return {AppleAdapter} configured official adapter
 */
export function officialAppleAdapter(
  domain: SubscriptionDomain = "ordinary",
): AppleAdapter {
  ensureApp();
  const bridge = process.env.MAHJONG_REVIEW_BRIDGE_ENABLED === "true";
  if ((domain === "review") !== bridge) {
    throw new Error("Apple subscription scope disabled");
  }
  const environment = configuredAppleEnvironment(domain,
    process.env.GCLOUD_PROJECT,
    process.env.MAHJONG_APPLE_SUBSCRIPTION_ENABLED === "true",
    process.env.MAHJONG_APPLE_ENVIRONMENT,
    process.env.MAHJONG_APPLE_REVIEW_ENABLED === "true");
  if (!environment) {
    throw new Error("Apple subscription service not configured");
  }
  const appleEnv = environment === "Production" ? Environment.PRODUCTION :
    Environment.SANDBOX;
  const key = process.env.MAHJONG_APPLE_PRIVATE_KEY;
  const keyID = process.env.MAHJONG_APPLE_KEY_ID;
  const issuer = process.env.MAHJONG_APPLE_ISSUER_ID;
  if (!key || !keyID || !/^[A-Z0-9]{10}$/.test(keyID) ||
      !validToken(issuer) || createPrivateKey(key).asymmetricKeyType !== "ec") {
    throw new Error("Apple subscription credentials not configured");
  }
  const roots = ["AppleIncRootCertificate.cer", "AppleRootCA-G2.cer",
    "AppleRootCA-G3.cer"].map((name) => readFileSync(join(__dirname,
    "../../apple-certificates", name)));
  const verifier = new SignedDataVerifier(roots, true, appleEnv, bundleId,
    environment === "Production" ? appAppleId : undefined);
  const client = new AppStoreServerAPIClient(key, keyID, issuer, bundleId,
    appleEnv);
  return {
    verifyTransaction: async (jws) => normalizeVerifiedTransaction(
      await verifier.verifyAndDecodeTransaction(boundedJWS(jws)), environment),
    latestSubscription: async (id) => {
      if (!validOriginalID(id)) throw new Error("invalid Apple chain");
      const refreshStartedMillis = Date.now();
      const response = await client.getAllSubscriptionStatuses(id);
      if (response.environment !== environment ||
          response.bundleId !== bundleId ||
          (environment === "Production" &&
            response.appAppleId !== appAppleId)) {
        throw new Error("wrong Apple response");
      }
      const matches = (response.data ?? []).flatMap(
        (group) => group.lastTransactions ?? []).filter(
        (item) => item.originalTransactionId === id);
      if (matches.length !== 1 || !matches[0].signedTransactionInfo ||
          typeof matches[0].status !== "number") {
        throw new Error("Apple subscription history unavailable");
      }
      const item = matches[0];
      const tx = await verifier.verifyAndDecodeTransaction(
        boundedJWS(item.signedTransactionInfo as string));
      const renewal = item.signedRenewalInfo ?
        await verifier.verifyAndDecodeRenewalInfo(
          boundedJWS(item.signedRenewalInfo)) : undefined;
      if (tx.originalTransactionId !== id) throw new Error("wrong Apple chain");
      return normalizeVerifiedStatus(tx, renewal, item.status as number,
        environment, refreshStartedMillis);
    },
    verifyNotification: async (jws) => {
      const n = await verifier.verifyAndDecodeNotification(boundedJWS(jws));
      if (!validToken(n.notificationUUID) ||
          typeof n.notificationType !== "string") {
        throw new Error("invalid Apple notification");
      }
      const data = n.data;
      const tx = data?.signedTransactionInfo ?
        await verifier.verifyAndDecodeTransaction(
          boundedJWS(data.signedTransactionInfo)) : undefined;
      const renewal = data?.signedRenewalInfo ?
        await verifier.verifyAndDecodeRenewalInfo(
          boundedJWS(data.signedRenewalInfo)) : undefined;
      const base = {notificationUUID: n.notificationUUID.toLowerCase(),
        notificationType: n.notificationType, environment};
      if (!tx) {
        if (renewal || !["TEST", "RENEWAL_EXTENSION",
          "EXTERNAL_PURCHASE_TOKEN"].includes(n.notificationType)) {
          throw new Error("missing Apple subscription transaction");
        }
        return base;
      }
      // A verified unrelated non-subscription event never grants access.
      if (!validProduct(tx.productId)) return base;
      const identity = normalizeVerifiedTransaction(tx, environment);
      if (renewal && (renewal.originalTransactionId !==
          identity.originalTransactionId ||
          renewal.environment !== environment ||
          !validMillis(renewal.signedDate))) {
        throw new Error("unmatched Apple notification renewal");
      }
      return {...base, originalTransactionId: identity.originalTransactionId,
        minimumSignedMillis: Math.max(identity.signedAtMillis,
          renewal?.signedDate ?? 0)};
    },
  };
}
/** @param {string} signedPayload Apple signed notification
 * @param {SubscriptionDomain} domain server-selected endpoint scope
 * @return {Promise<VerifiedNotification>} verified metadata only
 */
export function verifyAppleNotification(signedPayload: string,
  domain: SubscriptionDomain = "ordinary"): Promise<VerifiedNotification> {
  return officialAppleAdapter(domain).verifyNotification(signedPayload);
}
