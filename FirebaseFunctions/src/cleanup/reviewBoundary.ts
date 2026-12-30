//
//  reviewBoundary.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {getFirestore, type Transaction, type DocumentSnapshot}
  from "firebase-admin/firestore";
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";

type Identified = {uid: string; qa: boolean};

/**
 * @param {unknown} value Firestore ID
 * @return {string} Validated ID
 */
export function boundaryID(value: unknown): string {
  if (typeof value !== "string" || !value || value.length > 150 ||
      /[/\\]/.test(value) || value === "." || value === "..") {
    throw new HttpsError("invalid-argument", "ID が不正です。");
  }
  return value;
}

/**
 * Old unrelated pending documents may be malformed; still check all valid
 * identifiers in them, without guessing a UID from invalid data.
 * @param {unknown} value Stored identifier
 * @return {string | undefined} Valid ID if present
 */
function optionalID(value: unknown): string | undefined {
  try {
    return boundaryID(value);
  } catch {
    return undefined;
  }
}

/**
 * New review callables require email verification and the signed QA claim.
 * The corresponding allowlist document is checked separately in transaction.
 * @param {CallableRequest} req Request
 * @param {boolean} qaOnly Whether legacy callers are forbidden
 * @return {Identified} Identity and requested domain
 */
export function requestIdentity(
  req: CallableRequest, qaOnly: boolean,
): Identified {
  if (!req.auth || (qaOnly && req.auth.token?.email_verified !== true)) {
    throw new HttpsError("unauthenticated", "認証が必要です。");
  }
  const claim = req.auth.token?.reviewQA;
  if (claim !== undefined && typeof claim !== "boolean") {
    throw new HttpsError("permission-denied", "操作できません。");
  }
  const qa = claim === true;
  if (qaOnly && !qa) {
    throw new HttpsError("permission-denied", "操作できません。");
  }
  return {uid: boundaryID(req.auth.uid), qa};
}

/**
 * Each account must be in exactly one domain. Do not trust a UID alone.
 * @param {Transaction} tx Current transaction
 * @param {string} uid Account UID
 * @param {boolean} qa Expected domain
 */
export async function requireAccountDomain(
  tx: Transaction, uid: string, qa: boolean,
): Promise<void> {
  const marker = await tx.get(getFirestore().collection("reviewQAAccounts")
    .doc(boundaryID(uid)));
  if (marker.exists !== qa) {
    throw new HttpsError("permission-denied", "操作できません。");
  }
}

/**
 * Both the immutable marker and record field must agree. For legacy only,
 * old records without the field are valid.
 * @param {Transaction} tx Current transaction
 * @param {DocumentSnapshot} record Record snapshot
 * @param {boolean} qa Expected domain
 */
export async function requireRecordDomain(
  tx: Transaction, record: DocumentSnapshot, qa: boolean,
): Promise<void> {
  const marker = await tx.get(getFirestore().collection("reviewQARecords")
    .doc(record.id));
  const field = record.get("reviewQA");
  if (!record.exists || marker.exists !== qa ||
      (qa ? field !== true : field !== undefined && field !== false)) {
    throw new HttpsError("permission-denied", "操作できません。");
  }
}

/**
 * Refuse contaminated groups before any data change or profile read. The
 * display-name document itself is not queried until all marker checks pass.
 * @param {Transaction} tx Current transaction
 * @param {DocumentSnapshot} record Record snapshot
 * @param {boolean} qa Expected domain
 * @return {Promise<string[]>} Member UIDs
 */
export async function requireRecordRoster(
  tx: Transaction, record: DocumentSnapshot, qa: boolean,
): Promise<string[]> {
  await requireRecordDomain(tx, record, qa);
  const raw = record.get("memberIDs");
  const owner = boundaryID(record.get("createdBy"));
  if (!Array.isArray(raw) || !raw.length ||
      new Set(raw).size !== raw.length) {
    throw new HttpsError("failed-precondition", "記録の状態が不正です。");
  }
  const members = raw.map(boundaryID);
  if (!members.includes(owner)) {
    throw new HttpsError("failed-precondition", "記録の状態が不正です。");
  }
  const pending = await tx.get(record.ref.collection("pendingMembers"));
  const ids = new Set<string>(members);
  for (const item of pending.docs) {
    const id = optionalID(item.id);
    const memberID = optionalID(item.get("memberID"));
    if (qa && (!id || !memberID || id !== memberID)) {
      throw new HttpsError("failed-precondition", "記録の状態が不正です。");
    }
    // For legacy, malformed unrelated values are not cleanup targets. A
    // valid ID of the opposite domain still fails regardless of other fields.
    if (id) ids.add(id);
    if (memberID) ids.add(memberID);
  }
  for (const id of ids) await requireAccountDomain(tx, id, qa);
  return members;
}

/** New record Callables are review-only during the compatibility bridge.
 * Existing ordinary profile READ remains available, and legacy account
 * deletion has its own separate authorized internal path. The strict app
 * otherwise accepts only ordinary identities.
 * @param {CallableRequest} req Signed callable request
 * @param {boolean} allowOrdinaryRead Narrow profile read compatibility path
 * @return {Identified} UID and review domain
 */
export function requestReviewRecordIdentity(req: CallableRequest,
  allowOrdinaryRead = false): Identified {
  if (req.auth?.token?.email_verified !== true) {
    throw new HttpsError("unauthenticated", "認証が必要です。");
  }
  const bridge = process.env.MAHJONG_REVIEW_BRIDGE_ENABLED === "true";
  const identified = requestIdentity(req, bridge && !allowOrdinaryRead);
  if (identified.qa && !bridge) {
    throw new HttpsError("permission-denied", "操作できません。");
  }
  return identified;
}
