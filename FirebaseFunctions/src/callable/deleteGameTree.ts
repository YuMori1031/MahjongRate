//
//  deleteGameTree.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {FieldValue, getFirestore, type DocumentReference,
  type DocumentSnapshot, type Transaction} from "firebase-admin/firestore";
import {randomUUID} from "node:crypto";
import {HttpsError, onCall}
  from "firebase-functions/v2/https";
import {ensureApp} from "../admin";
import {documentID} from "../cleanup/recordMembership";
import {requirePaidOwnerEntitlement} from "../cleanup/subscriptionEntitlement";
import {callableOptions} from "./options";
import {requestReviewRecordIdentity, requireAccountDomain, requireRecordRoster}
  from "../cleanup/reviewBoundary";

const maxRounds = 20;
const maxScores = 10;
type Ref = DocumentReference;
type Snap = DocumentSnapshot;

/** @return {HttpsError} Unsafe or stale tree */
function unsafe(): HttpsError {
  return new HttpsError("failed-precondition",
    "記録の構成が変更されたか不正です。再読み込みしてください。");
}

/** Check authorization in the same transaction as every destructive write.
 * @param {Transaction} tx Transaction
 * @param {string} caller UID
 * @param {Ref} record Group
 * @param {Ref} result Result
 * @param {Ref} marker Permanent target tombstone
 * @param {Ref} resultMarker Permanent result tombstone
 * @param {string | undefined} roundID Round target
 * @param {boolean} qa Review domain
 * @return {Promise<boolean>} Already completed
 */
async function authorize(tx: Transaction, caller: string, record: Ref,
  result: Ref, marker: Ref, resultMarker: Ref, roundID: string | undefined,
  qa: boolean):
  Promise<boolean> {
  const db = getFirestore();
  const [group, account, groupLock, parent, tomb] =
    await tx.getAll(record, db.doc(`accountDeletionLocks/${caller}`),
      db.doc(`recordDeletionLocks/${record.id}`), result, marker);
  await requireAccountDomain(tx, caller, qa);
  const data = group.data();
  if (account.exists || groupLock.exists || !data ||
      "deletingBy" in data || data.createdBy !== caller ||
      !Array.isArray(data.memberIDs) || !data.memberIDs.includes(caller)) {
    throw new HttpsError("permission-denied", "管理者のみ操作できます。");
  }
  await requireRecordRoster(tx, group, qa);
  if (roundID && (await tx.get(resultMarker)).exists) throw unsafe();
  if (tomb.exists) {
    const target = roundID ?
      await tx.get(result.collection("gameRounds").doc(roundID)) : parent;
    if (tomb.get("completed") !== true || target.exists ||
        (qa ? tomb.get("reviewQA") !== true :
          tomb.get("reviewQA") === true)) throw unsafe();
    return true;
  }
  if (!parent.exists || parent.get("gameRecordID") !== record.id) {
    throw unsafe();
  }
  await requirePaidOwnerEntitlement(tx, caller, qa ? "review" : "ordinary");
  return false;
}

/** List only known children. listDocuments also reports missing parents.
 * @param {Ref} ref Document
 * @param {string | undefined} allowed Child collection
 * @param {number} cap Maximum permitted direct children
 * @return {Promise<Ref[]>} Known direct references
 */
async function knownChildren(ref: Ref, allowed: string | undefined,
  cap: number): Promise<Ref[]> {
  const collections = await ref.listCollections();
  if (collections.some((c) => c.id !== allowed)) throw unsafe();
  if (!collections.length) return [];
  const children = await collections[0].listDocuments();
  if (children.length > cap) throw unsafe();
  for (const child of children) documentID(child.id);
  return children;
}

/** @param {Snap[]} rows Query snapshots
 * @param {Ref[]} refs Preflight references
 */
function checkSame(rows: Snap[], refs: Ref[]): void {
  const paths = new Set(refs.map((r) => r.path));
  if (rows.length !== paths.size ||
      rows.some((row) => !paths.has(row.ref.path))) throw unsafe();
}

/** Delete the bounded canonical tree atomically. Unknown paths are retained,
 * not guessed or removed. All client mutations to unknown paths are denied.
 * @param {string} caller Verified caller
 * @param {string} recordID Record
 * @param {string} resultID Result
 * @param {string | undefined} roundID Optional round
 * @param {boolean} qa Review domain
 */
async function deleteTree(caller: string, recordID: string, resultID: string,
  roundID: string | undefined, qa: boolean): Promise<void> {
  const db = getFirestore();
  const record = db.doc(`gameRecords/${recordID}`);
  const result = record.collection("gameResults").doc(resultID);
  const resultMarker = record.collection("resultDeletionLocks").doc(resultID);
  const marker = roundID ? record.collection("roundDeletionLocks")
    .doc(resultID).collection("rounds").doc(roundID) : resultMarker;
  if (await db.runTransaction((tx) =>
    authorize(tx, caller, record, result, marker, resultMarker, roundID, qa))) {
    return;
  }

  // Server listDocuments detects orphaned descendants with missing parents.
  // A result or target round only contains the canonical bounded hierarchy.
  const rounds = await knownChildren(result, "gameRounds", maxRounds);
  const targets = roundID ? rounds.filter((r) => r.id === roundID) : rounds;
  if (roundID && targets.length !== 1) {
    if (await db.runTransaction((tx) => authorize(tx, caller, record, result,
      marker, resultMarker, roundID, qa))) return;
    throw unsafe();
  }
  const scores = new Map<string, Ref[]>();
  for (const round of targets) {
    const rows = await knownChildren(round, "scores", maxScores);
    // No unknown score descendants; capped at 20 x 10.
    await Promise.all(rows.map((row) => knownChildren(row, undefined, 0)));
    scores.set(round.id, rows);
  }

  await db.runTransaction(async (tx) => {
    if (await authorize(tx, caller, record, result, marker, resultMarker,
      roundID, qa)) return;
    const currentRounds = (await tx.get(result.collection("gameRounds")
      .limit(maxRounds + 1))).docs;
    checkSame(currentRounds, rounds);
    if (currentRounds.some((r) => r.get("gameRecordID") !== recordID ||
      r.get("gameResultID") !== resultID ||
      !Number.isInteger(r.get("roundNumber")) ||
      r.get("roundNumber") < 1 || r.get("roundNumber") > maxRounds) ||
      new Set(currentRounds.map((r) => r.get("roundNumber"))).size !==
      currentRounds.length) throw unsafe();
    const currentScores: Snap[] = [];
    for (const target of targets) {
      const rows = (await tx.get(target.collection("scores")
        .limit(maxScores + 1))).docs;
      checkSame(rows, scores.get(target.id) ?? []);
      if (rows.some((row) => row.get("gameRecordID") !== recordID ||
        row.get("gameResultID") !== resultID ||
        row.get("gameRoundID") !== target.id)) throw unsafe();
      currentScores.push(...rows);
    }
    // Query reads are in the transaction, so concurrent score/round writers
    // force retry; a new/removed doc changes the preflight set and aborts.
    const changes = currentRounds.filter((row) => row.id !== roundID);
    if (currentScores.length + currentRounds.length + 3 > 500) throw unsafe();
    tx.create(marker, {uid: caller, completed: true,
      ...(qa ? {reviewQA: true} : {})});
    for (const row of currentScores) tx.delete(row.ref);
    if (!roundID) {
      for (const row of currentRounds) tx.delete(row.ref);
      tx.delete(result);
    } else {
      const revision = randomUUID();
      tx.delete(result.collection("gameRounds").doc(roundID));
      changes.sort((a, b) => a.get("roundNumber") - b.get("roundNumber") ||
        a.id.localeCompare(b.id));
      changes.forEach((r, i) => {
        if (r.get("roundNumber") !== i + 1) {
          tx.update(r.ref, {roundNumber: i + 1, scoreRevision: revision});
        }
      });
      tx.update(result, {roundWriteRevision: revision});
    }
    tx.update(record, {updatedAt: FieldValue.serverTimestamp()});
  });
}

export const deleteGameResult = onCall(callableOptions, async (req) => {
  const {uid: caller, qa} = requestReviewRecordIdentity(req);
  ensureApp();
  await deleteTree(caller, documentID(req.data?.recordID),
    documentID(req.data?.resultID), undefined, qa);
  return {ok: true};
});

export const deleteGameRound = onCall(callableOptions, async (req) => {
  const {uid: caller, qa} = requestReviewRecordIdentity(req);
  ensureApp();
  await deleteTree(caller, documentID(req.data?.recordID),
    documentID(req.data?.resultID), documentID(req.data?.roundID), qa);
  return {ok: true};
});
