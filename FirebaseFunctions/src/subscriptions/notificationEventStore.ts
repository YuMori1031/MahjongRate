//
//  notificationEventStore.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {getFirestore, Timestamp} from "firebase-admin/firestore";
import {subscriptionCollection as col, type SubscriptionDomain}
  from "./reviewSubscriptionScope";

// A lease is longer than the server function timeout, so another instance
// cannot overlap a live handler. If the process crashes, a later retry can
// reclaim after expiration. Completion markers can be TTL-managed only
// after an explicit retention/cost decision (no TTL deployment here).
const leaseMs = 120 * 1000;
const retentionMs = 30 * 24 * 60 * 60 * 1000;

/**
 * Claim a verified notification only. Server-only doc IDs are SHA256 of env
 * plus notification UUID; no raw JWS, transaction ID, or UID is persisted.
 * @param {string} key event key
 * @param {string} token per-attempt lease token
 * @param {SubscriptionDomain} domain trusted endpoint scope
 * @return {Promise<string>} acquired/complete/busy
 */
export async function claimNotification(key: string, token: string,
  domain: SubscriptionDomain = "ordinary"):
  Promise<"acquired" | "complete" | "busy"> {
  const db = getFirestore();
  const ref = db.collection(col(domain, "NotificationEvents"))
    .doc(key);
  return db.runTransaction(async (tx) => {
    const current = await tx.get(ref);
    const now = Timestamp.now();
    if (current.exists) {
      const d = current.data();
      if (d?.state === "complete") {
        return d.completedAt instanceof Timestamp &&
          d.expiresAt instanceof Timestamp &&
          d.expiresAt.toMillis() > d.completedAt.toMillis() ?
          "complete" : "busy";
      }
      if (d?.state !== "processing" || typeof d?.leaseToken !== "string" ||
          !(d?.leaseUntil instanceof Timestamp)) {
        // Unknown/corrupt marker is never overwritten automatically.
        return "busy";
      }
      if (d.leaseUntil.toMillis() > now.toMillis()) return "busy";
    }
    tx.set(ref, {state: "processing", leaseToken: token,
      leaseUntil: Timestamp.fromMillis(now.toMillis() + leaseMs),
      updatedAt: now});
    return "acquired";
  });
}

/**
 * Complete only the current attempt's lease, not a later retry.
 * @param {string} key event key
 * @param {string} token per-attempt lease token
 * @param {SubscriptionDomain} domain trusted endpoint scope
 */
export async function completeNotification(key: string, token: string,
  domain: SubscriptionDomain = "ordinary"):
  Promise<void> {
  const db = getFirestore();
  const ref = db.collection(col(domain, "NotificationEvents"))
    .doc(key);
  await db.runTransaction(async (tx) => {
    const d = (await tx.get(ref)).data();
    if (d?.state !== "processing" || d?.leaseToken !== token) {
      throw new Error("Notification lease no longer current");
    }
    const now = Timestamp.now();
    tx.set(ref, {state: "complete", completedAt: now,
      expiresAt: Timestamp.fromMillis(now.toMillis() + retentionMs)});
  });
}

/**
 * Release only own processing lease. A completed event is never erased.
 * @param {string} key event key
 * @param {string} token per-attempt lease token
 * @param {SubscriptionDomain} domain trusted endpoint scope
 */
export async function releaseNotification(key: string, token: string,
  domain: SubscriptionDomain = "ordinary"):
  Promise<void> {
  const db = getFirestore();
  const ref = db.collection(col(domain, "NotificationEvents"))
    .doc(key);
  await db.runTransaction(async (tx) => {
    const d = (await tx.get(ref)).data();
    if (d?.state === "processing" && d?.leaseToken === token) tx.delete(ref);
  });
}
