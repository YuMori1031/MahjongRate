//
//  appleNotificationV2.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {onRequest} from "firebase-functions/v2/https";
import {ensureApp} from "../admin";
import {appleSecrets, verifyAppleNotification} from "./apple";
import {reconcileBoundTransaction} from "./entitlements";
import {processAppleNotification} from "./notificationPolicy";
import {claimNotification, completeNotification, releaseNotification}
  from "./notificationEventStore";
import {type SubscriptionDomain} from "./reviewSubscriptionScope";

// Public HTTPS transport only; authenticity is the verified Apple's signed
// JWS, not a Firebase-user login. No unsigned/test grant path is exported.
/** @param {SubscriptionDomain} domain fixed server endpoint scope
 * @return {object} HTTPS function
 */
function notificationEndpoint(domain: SubscriptionDomain) {
  return onRequest({
    region: "asia-northeast2", minInstances: 0, maxInstances: 1,
    memory: "256MiB", cpu: 1, concurrency: 4, timeoutSeconds: 60,
    secrets: appleSecrets,
  }, async (req, res) => {
    if (req.method === "POST" && !req.is("application/json")) {
      res.status(415).end();
      return;
    }
    ensureApp();
    const status = await processAppleNotification(req.method, req.body, {
      verify: (jws) => verifyAppleNotification(jws, domain),
      reconcile: (id, env, watermark) =>
        reconcileBoundTransaction(id, env, watermark, domain),
      claim: (key, token) => claimNotification(key, token, domain),
      complete: (key, token) => completeNotification(key, token, domain),
      release: (key, token) => releaseNotification(key, token, domain),
    });
    if (status === 405) res.set("Allow", "POST");
    // Generic empty response; never expose decoded metadata or receipts.
    res.status(status).end();
  });
}

export const appleNotificationV2 = notificationEndpoint("ordinary");
export const appleReviewNotificationV2 = notificationEndpoint("review");
