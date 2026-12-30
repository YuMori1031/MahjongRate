//
//  reviewSubscriptionScope.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

export type SubscriptionDomain = "ordinary" | "review";
export type SubscriptionCollection = "AccountTokens" | "TokenOwners" |
  "TransactionOwners" | "States" | "Entitlements" | "NotificationEvents" |
  "ReplayTombstones";

/** The caller never selects this domain. Firebase signed token, fresh Admin
 * claims and the server-only marker must all agree. No partial review identity
 * is downgraded to ordinary, even when the review feature is disabled.
 * @param {string | undefined} project configured Firebase project
 * @param {boolean} enabled server review feature flag
 * @param {unknown} tokenClaim authenticated Firebase token claim
 * @param {unknown} liveClaim fresh Admin Auth claim
 * @param {boolean} marker server-only review account marker exists
 * @return {SubscriptionDomain | undefined} exact eligible domain
 */
export function subscriptionDomainForIdentity(project: string | undefined,
  enabled: boolean, tokenClaim: unknown, liveClaim: unknown,
  marker: boolean): SubscriptionDomain | undefined {
  if (tokenClaim === true && liveClaim === true && marker === true) {
    return project === "mahjongrate" && enabled === true ? "review" : undefined;
  }
  if (marker !== false || (tokenClaim !== undefined && tokenClaim !== false) ||
      (liveClaim !== undefined && liveClaim !== false)) return;
  return project === "mahjongrate" || project === "mahjongrate-test" ?
    "ordinary" : undefined;
}

/** Every mutation must re-check the marker in its own transaction. A stale
 * authenticated session or notification cannot regrant after marker removal.
 * @param {SubscriptionDomain} domain server-selected scope
 * @param {boolean} marker server-only marker exists
 * @return {boolean} marker agrees with scope
 */
export function markerMatches(domain: SubscriptionDomain,
  marker: boolean): boolean {
  return marker === (domain === "review");
}

/** Review subscriptions never share any entitlement or ledger collection.
 * @param {SubscriptionDomain} domain trusted scope
 * @param {SubscriptionCollection} suffix server collection kind
 * @return {string} canonical collection name
 */
export function subscriptionCollection(domain: SubscriptionDomain,
  suffix: SubscriptionCollection): string {
  if (domain !== "ordinary" && domain !== "review") {
    throw new Error("invalid subscription domain");
  }
  return (domain === "review" ? "reviewSubscription" : "subscription") + suffix;
}

/** Production endpoints use fixed app/environment configuration, never a JWS
 * header or client parameter to select the Apple trust domain.
 * @param {SubscriptionDomain} domain trusted scope
 * @param {string | undefined} project configured Firebase project
 * @param {boolean} ordinaryEnabled ordinary configuration flag
 * @param {string | undefined} ordinaryEnvironment ordinary configured env
 * @param {boolean} reviewEnabled separate review-only gate
 * @return {"Production" | "Sandbox" | undefined} exact trust environment
 */
export function configuredAppleEnvironment(domain: SubscriptionDomain,
  project: string | undefined, ordinaryEnabled: boolean,
  ordinaryEnvironment: string | undefined, reviewEnabled: boolean):
  "Production" | "Sandbox" | undefined {
  if (domain === "review") {
    return project === "mahjongrate" && reviewEnabled === true ?
      "Sandbox" : undefined;
  }
  if (domain !== "ordinary" || !ordinaryEnabled) return;
  if (project === "mahjongrate" && ordinaryEnvironment === "Production") {
    return "Production";
  }
  if (project === "mahjongrate-test" && ordinaryEnvironment === "Sandbox") {
    return "Sandbox";
  }
  return undefined;
}
