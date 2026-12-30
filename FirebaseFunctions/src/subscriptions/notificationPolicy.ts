//
//  notificationPolicy.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {createHash, randomUUID} from "node:crypto";

export type NotificationEnvironment = "Production" | "Sandbox";
export type VerifiedNotification = {
  notificationUUID: string;
  notificationType: string;
  environment: NotificationEnvironment;
  originalTransactionId?: string;
  minimumSignedMillis?: number;
};

type ClaimResult = "acquired" | "complete" | "busy";
export type NotificationDependencies = {
  // The production dependency must verify the full signed Apple payload and
  // every included nested JWS, including app/environment/product metadata.
  verify: (jws: string) => Promise<VerifiedNotification>;
  reconcile: (transactionID: string, env: NotificationEnvironment,
    minimumSignedMillis?: number) => Promise<unknown>;
  claim: (key: string, token: string) => Promise<ClaimResult>;
  complete: (key: string, token: string) => Promise<void>;
  release: (key: string, token: string) => Promise<void>;
};

const maxPayload = 256 * 1024;
// No transaction only for known non-transaction payload categories; the
// verifier also checks the signed payload variant and app/environment.
const noTransactionTypes = new Set(["TEST", "RENEWAL_EXTENSION",
  "EXTERNAL_PURCHASE_TOKEN"]);

/**
 * Reject malformed requests before verifier/Firestore work. Only the Apple
 * responseBodyV2 signedPayload property is accepted; never use raw metadata.
 * @param {unknown} body HTTP JSON body
 * @return {string | undefined} JWS if structurally plausible
 */
function payload(body: unknown): string | undefined {
  if (!body || typeof body !== "object" || Array.isArray(body)) return;
  const row = body as Record<string, unknown>;
  if (Object.keys(row).length !== 1 || typeof row.signedPayload !== "string" ||
      row.signedPayload.length > maxPayload ||
      !/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(
        row.signedPayload)) return;
  return row.signedPayload;
}

/**
 * A second narrow sanity check on the trusted verifier adapter's output.
 * @param {VerifiedNotification} event verified metadata only
 * @return {boolean} expected normalized values
 */
function validEvent(event: VerifiedNotification): boolean {
  return !!event && typeof event.notificationUUID === "string" &&
    /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(
      event.notificationUUID) &&
    typeof event.notificationType === "string" &&
    /^[A-Z][A-Z0-9_]{0,79}$/.test(event.notificationType) &&
    (event.environment === "Production" || event.environment === "Sandbox") &&
    ((event.originalTransactionId === undefined &&
      noTransactionTypes.has(event.notificationType)) ||
      (typeof event.originalTransactionId === "string" &&
        /^[0-9]{1,64}$/.test(event.originalTransactionId))) &&
    (event.minimumSignedMillis === undefined ||
      (Number.isSafeInteger(event.minimumSignedMillis) &&
        event.minimumSignedMillis > 0));
}

/**
 * Notification V2 handler protocol and durable dedup lease. Never use a
 * notification's raw type/status to set an entitlement. Every supported
 * transaction event asks the bound-transaction adapter for current state.
 * The production wrapper supplies the official verifier/real store only;
 * injected dependencies exist to test this isolated policy, not a mock route.
 * @param {string} method HTTP method
 * @param {unknown} body HTTP JSON body
 * @param {NotificationDependencies} deps trusted server dependencies
 * @return {Promise<number>} HTTP acknowledgement status
 */
export async function processAppleNotification(method: string, body: unknown,
  deps: NotificationDependencies): Promise<number> {
  if (method !== "POST") return 405;
  const jws = payload(body);
  if (!jws) return 400;
  let verified: VerifiedNotification;
  try {
    verified = await deps.verify(jws);
  } catch {
    // Missing production config, verifier/cert outage or invalid signature:
    // no entitlement/dedup writes. No raw error/JWS passed into logs.
    return 503;
  }
  if (!validEvent(verified)) return 400;
  const key = createHash("sha256").update(verified.environment + ":" +
    verified.notificationUUID.toLowerCase()).digest("hex");
  const token = randomUUID();
  let acquired = false;
  try {
    const result = await deps.claim(key, token);
    if (result === "complete") return 200;
    if (result !== "acquired") return 503;
    acquired = true;
    // A legitimate verified TEST or other non-subscription notification might
    // have no relevant transaction. A bound transaction is never inferred
    // from arbitrary input. Unbound reconciliation does not grant entitlement.
    if (verified.originalTransactionId !== undefined) {
      await deps.reconcile(verified.originalTransactionId,
        verified.environment, verified.minimumSignedMillis);
    }
    await deps.complete(key, token);
    return 200;
  } catch {
    if (acquired) {
      // Retry can safely re-fetch current Apple status. If release fails, an
      // expired lease is reclaimable; do not acknowledge uncompleted work.
      try {
        await deps.release(key, token);
      } catch {/* retry after lease */}
    }
    return 503;
  }
}
