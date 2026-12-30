//
//  resultAuthorship.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {FieldValue, type Firestore, type Transaction,
  type QueryDocumentSnapshot} from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {requireRecordRoster} from "./reviewBoundary";
import {documentID} from "./recordMembership";

const resultCollections = ["gameResults", "gameRounds"] as const;
const pageSize = 100;
const maxPages = 20;

/**
 * 作者UIDのある新形式だけを対象にする。退会済みの記録にも作者が
 * 残るため、所属クエリとは別のcollection-group索引を使う。
 * @param {Firestore} db Firestore
 * @param {string} uid 退会者
 */
export async function preflightResultAuthorship(
  db: Firestore, uid: string,
): Promise<void> {
  documentID(uid);
  for (const collection of resultCollections) {
    await db.collectionGroup(collection).where("createdBy", "==", uid)
      .select("createdBy").limit(1).get();
  }
}

/**
 * Confirm every authored document is canonical and in the caller domain.
 * No mutation is allowed until the full bounded preflight succeeds.
 * @param {Firestore} db Firestore
 * @param {Transaction} tx Existing lock transaction
 * @param {string} uid Account UID
 * @param {boolean} qa Expected scope
 */
export async function checkAuthorshipDomain(
  db: Firestore, tx: Transaction, uid: string, qa: boolean,
): Promise<void> {
  for (const collection of resultCollections) {
    const rows = await tx.get(db.collectionGroup(collection)
      .where("createdBy", "==", uid).select("createdBy")
      .limit(pageSize * maxPages + 1));
    if (rows.size > pageSize * maxPages) {
      throw new HttpsError("resource-exhausted", "記録件数を確認できません。");
    }
    await checkRows(db, tx, collection, rows.docs, uid, qa);
  }
}

/**
 * @param {Firestore} db Firestore
 * @param {Transaction} tx Current transaction
 * @param {string} collection Exact authored collection
 * @param {QueryDocumentSnapshot[]} rows Author-only snapshots
 * @param {string} uid Account UID
 * @param {boolean} qa Expected scope
 */
async function checkRows(db: Firestore, tx: Transaction, collection: string,
  rows: QueryDocumentSnapshot[], uid: string, qa: boolean): Promise<void> {
  const roots = new Set<string>();
  for (const row of rows) {
    const p = row.ref.path.split("/");
    const canonical = p[0] === "gameRecords" && p[2] === "gameResults" &&
      (collection === "gameResults" ? p.length === 4 :
        p.length === 6 && p[4] === "gameRounds");
    if (!canonical || row.get("createdBy") !== uid) {
      throw new HttpsError("failed-precondition", "記録の形式を確認できません。");
    }
    roots.add(documentID(p[1]));
  }
  for (const id of roots) {
    const record = await tx.get(db.doc("gameRecords/" + id));
    await requireRecordRoster(tx, record, qa);
  }
}

/**
 * 退会ロック確定後、作者UIDのみ削除する。対局・局・点数・更新時刻
 * は変更せず、旧形式と同じ管理者編集専用状態になる。
 * @param {Firestore} db Firestore
 * @param {string} uid 退会者
 * @param {boolean} qa Expected scope
 */
export async function scrubResultAuthorship(
  db: Firestore, uid: string, qa = false,
): Promise<void> {
  documentID(uid);
  for (const collection of resultCollections) {
    const query = db.collectionGroup(collection)
      .where("createdBy", "==", uid).select("createdBy");
    for (let i = 0; i < maxPages; i++) {
      const changed = await db.runTransaction(async (tx) => {
        const page = await tx.get(query.limit(pageSize));
        await checkRows(db, tx, collection, page.docs, uid, qa);
        for (const item of page.docs) {
          tx.update(item.ref, {createdBy: FieldValue.delete()});
        }
        return page.size;
      });
      // 更新済みは検索から外れるので、次の先頭ページから再開できる。
      if (changed < pageSize) break;
      if (i === maxPages - 1 && !(await query.limit(1).get()).empty) {
        throw new HttpsError("resource-exhausted",
          "データ整理を続けるため、もう一度退会操作をしてください。");
      }
    }
  }
}
