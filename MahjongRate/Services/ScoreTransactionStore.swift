//
//  ScoreTransactionStore.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import FirebaseAuth
import FirebaseFirestore

/// 対局結果の全局を対象にする書き込み窓口。サーバーの応答を待ち、
/// 古い編集状態や削除済みの親から子データを作らない。
struct ScoreTransactionStore {
    enum Failure: LocalizedError {
        case changed, missing, malformed, limit, unauthorized, tooLarge, usedPlayer, unavailablePlayer

        var errorDescription: String? {
            switch self {
            case .changed: return "ほかの端末で対局が変更されました。入力内容を確認し、画面を開き直してください。"
            case .missing: return "対局または局が削除されています。"
            case .malformed: return "既存データに不足または不正な値があり、安全に保存できません。"
            case .limit: return "この対局は最大20戦まで登録できます。"
            case .unauthorized: return "この対局を編集できません。"
            case .tooLarge: return "安全に一括削除できる件数を超えています。"
            case .usedPlayer: return "過去の局で記録または参加対象になっているプレイヤーは外せません。"
            case .unavailablePlayer: return "追加されたプレイヤーが存在しないか、削除されています。"
            }
        }
    }

    struct Existing {
        fileprivate let round: DocumentSnapshot
        fileprivate let documents: [QueryDocumentSnapshot]
        let scoresByPlayer: [String: Score]
        let documentIDsByPlayer: [String: String]
    }

    let recordID: String
    let resultID: String
    private var db: Firestore { Firestore.firestore() }
    private var recordRef: DocumentReference { db.collection("gameRecords").document(recordID) }
    private var resultRef: DocumentReference { recordRef.collection("gameResults").document(resultID) }
    private var roundsRef: CollectionReference { resultRef.collection("gameRounds") }

    /// 欠落した任意フィールドも含め、読込時の生データで比較する。
    private static func equal(_ lhs: DocumentSnapshot, _ rhs: DocumentSnapshot) -> Bool {
        guard lhs.exists == rhs.exists else { return false }
        guard let a = lhs.data(), let b = rhs.data() else { return !lhs.exists && !rhs.exists }
        return NSDictionary(dictionary: a).isEqual(to: b)
    }

    private static func sameDocuments(_ lhs: [QueryDocumentSnapshot], _ rhs: [QueryDocumentSnapshot]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        let right = Dictionary(uniqueKeysWithValues: rhs.map { ($0.documentID, $0) })
        return lhs.allSatisfy { current in
            guard let old = right[current.documentID] else { return false }
            return equal(current, old)
        }
    }

    private static func verify(_ txn: Transaction, _ rows: [QueryDocumentSnapshot]) throws {
        for row in rows {
            guard equal(try txn.getDocument(row.reference), row) else { throw Failure.changed }
        }
    }

    @discardableResult
    private static func requireWritable(_ txn: Transaction, recordRef: DocumentReference, uid: String) throws -> DocumentSnapshot {
        let snapshot = try txn.getDocument(recordRef)
        guard snapshot.exists else { throw Failure.missing }
        guard let data = snapshot.data(),
              let members = data["memberIDs"] as? [String],
              members.contains(uid), data["deletingBy"] == nil else { throw Failure.unauthorized }
        return snapshot
    }

    private static func requireActivePlayers(_ txn: Transaction, record: DocumentReference, ids: [String]) throws {
        for id in ids {
            let player = try txn.getDocument(record.collection("players").document(id))
            guard player.exists, let data = player.data(), data["archived"] as? Bool != true else {
                throw Failure.unavailablePlayer
            }
        }
    }

    private static func requireResult(_ txn: Transaction, _ baseline: DocumentSnapshot) throws {
        let current = try txn.getDocument(baseline.reference)
        guard current.exists else { throw Failure.missing }
        guard equal(current, baseline) else { throw Failure.changed }
    }

    /// 旧データでupdatedAtが欠けても、元の文書とIDはそのまま保持する。
    func loadExisting(roundID: String) async throws -> Existing {
        let ref = roundsRef.document(roundID)
        let round = try await ref.getDocument(source: .server)
        guard round.exists else { throw Failure.missing }
        let model = try round.data(as: GameRound.self)
        guard model.gameRecordID == recordID, model.gameResultID == resultID else { throw Failure.malformed }
        let docs = try await ref.collection("scores").getDocuments(source: .server).documents
        let latest = try await ref.getDocument(source: .server)
        guard Self.equal(round, latest) else { throw Failure.changed }
        var scores: [String: Score] = [:]
        var documentIDs: [String: String] = [:]
        for doc in docs {
            let score = try FirestoreStorage.decodeScore(doc)
            guard scores[score.playerID] == nil,
                  !score.playerID.isEmpty,
                  score.gameRecordID == recordID, score.gameResultID == resultID,
                  score.gameRoundID == roundID else { throw Failure.malformed }
            scores[score.playerID] = score
            documentIDs[score.playerID] = doc.documentID
        }
        return Existing(round: round, documents: docs, scoresByPlayer: scores, documentIDsByPlayer: documentIDs)
    }

    private func baselineResult() async throws -> DocumentSnapshot {
        let baseline = try await resultRef.getDocument(source: .server)
        guard baseline.exists else { throw Failure.missing }
        return baseline
    }

    private static func writeScore(_ score: Score, ref: DocumentReference, txn: Transaction) throws {
        let encoded = try Firestore.Encoder().encode(score)
        txn.setData(encoded, forDocument: ref, merge: true)
    }

    /// roundWriteRevisionを全候補版の局変更で進める。クエリ結果はトランザクションの
    /// 外側で取得し、トランザクション内では結果親と取得済み全文書を再確認する。
    /// 古いクライアントによる未知の文書追加まで防ぐには対応するRulesへの移行が必要。
    func save(result: GameResult, roundID: String, expectedRoundNumber: Int,
              loaded: Existing?, scores: [Score]) async throws {
        guard let uid = Auth.auth().currentUser?.uid else { throw Failure.unauthorized }
        let resultBaseline = try await baselineResult()
        let latest = try resultBaseline.data(as: GameResult.self)
        let expectedIDs: [String]
        if let loaded {
            let round = try loaded.round.data(as: GameRound.self)
            expectedIDs = round.playerIDs ?? result.playerIDs
        } else {
            expectedIDs = result.playerIDs
        }
        let roster = Set(expectedIDs)
        guard latest.gameRecordID == recordID, latest.createdBy == result.createdBy,
              latest.playerIDs == result.playerIDs,
              latest.basePoints == result.basePoints, latest.rate == result.rate,
              latest.settlementRule == result.settlementRule else { throw Failure.changed }
        guard latest.validatedActiveScores(for: RoundScoreSnapshot(expectedPlayerIDs: expectedIDs,
                                                                  roundID: roundID, scores: scores)) != nil
        else { throw Failure.malformed }

        let ref = roundsRef.document(roundID)
        var knownRounds: [QueryDocumentSnapshot] = []
        var savedRound: GameRound?
        if let loaded {
            let actual = try await loadExisting(roundID: roundID)
            guard Self.equal(actual.round, loaded.round),
                  Self.sameDocuments(actual.documents, loaded.documents) else { throw Failure.changed }
            // 既存局の不足プレイヤーを黙って0点で補完しない。
            guard roster == Set(loaded.scoresByPlayer.keys) else { throw Failure.malformed }
        } else {
            knownRounds = try await roundsRef.getDocuments(source: .server).documents
            guard knownRounds.count < 20 else { throw Failure.limit }
            let rounds = try knownRounds.map { try $0.data(as: GameRound.self) }
            let maximum = rounds.map(\.roundNumber).max() ?? 0
            guard rounds.allSatisfy({ $0.gameRecordID == recordID && $0.gameResultID == resultID && $0.roundNumber > 0 }),
                  Set(rounds.map(\.roundNumber)).count == rounds.count,
                  maximum < Int.max, maximum + 1 == expectedRoundNumber else { throw Failure.changed }
            savedRound = GameRound(id: roundID, gameRecordID: recordID, gameResultID: resultID,
                                   roundNumber: expectedRoundNumber, playerIDs: expectedIDs, createdBy: uid)
        }

        let revision = UUID().uuidString
        let record = recordRef
        let resultParent = resultRef
        let rows = knownRounds
        let newRound = savedRound
        _ = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                try Self.requireWritable(txn, recordRef: record, uid: uid)
                try Self.requireResult(txn, resultBaseline)
                if let loaded {
                    let current = try txn.getDocument(ref)
                    guard current.exists else { throw Failure.missing }
                    guard Self.equal(current, loaded.round) else { throw Failure.changed }
                    try Self.verify(txn, loaded.documents)
                } else {
                    try Self.requireActivePlayers(txn, record: record, ids: expectedIDs)
                    try Self.verify(txn, rows)
                    guard !(try txn.getDocument(ref)).exists else { throw Failure.changed }
                    // 親が欠落した旧孤児データの既知IDも上書きしない。
                    for score in scores {
                        guard !(try txn.getDocument(ref.collection("scores").document(score.playerID))).exists
                        else { throw Failure.changed }
                    }
                }
                // ここまで全て読み取り。以降は一括コミットのみ。
                txn.updateData(["roundWriteRevision": revision], forDocument: resultParent)
                if let newRound {
                    var fields = try Firestore.Encoder().encode(newRound)
                    fields["scoreRevision"] = revision
                    txn.setData(fields, forDocument: ref)
                } else {
                    txn.updateData(["scoreRevision": revision, "playerIDs": expectedIDs], forDocument: ref)
                }
                for score in scores {
                    let docID = loaded?.documentIDsByPlayer[score.playerID] ?? score.playerID
                    try Self.writeScore(score, ref: ref.collection("scores").document(docID), txn: txn)
                }
                return true
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }
    }

    /// 結果の編集時点で参照している全局・得点を確認し、過去の参加者を外さない。
    /// 新たな参加者の追加で旧局の集計対象が変わらないよう、旧局の期待IDを固定する。
    func updateResult(initial: GameResult, title: String, date: Date, rate: Double, basePoints: Int,
                      settlementRule: SettlementRule?, playerIDs: [String]) async throws {
        if title != initial.title { try ContentSafety.require(title) }
        guard let uid = Auth.auth().currentUser?.uid else { throw Failure.unauthorized }
        let updated = GameResult(id: resultID, gameRecordID: recordID, date: date, title: title, rate: rate,
                                 basePoints: basePoints, settlementRule: settlementRule, playerIDs: playerIDs,
                                 createdBy: initial.createdBy)
        guard updated.hasValidCalculationSettings, !title.isEmpty,
              settlementRule.map({ playerIDs.count >= $0.seats }) ?? true else { throw Failure.malformed }

        let baselineRecord = try await recordRef.getDocument(source: .server)
        guard baselineRecord.exists else { throw Failure.missing }
        let baseline = try await baselineResult()
        let latest = try baseline.data(as: GameResult.self)
        // NaNだった旧データも同じ内容からの修正なら許可する。
        guard initial.gameRecordID == recordID, latest.gameRecordID == recordID,
              initial.id == resultID, latest.createdBy == initial.createdBy,
              latest.title == initial.title, latest.date == initial.date,
              (latest.rate == initial.rate || (latest.rate.isNaN && initial.rate.isNaN)),
              latest.basePoints == initial.basePoints, latest.settlementRule == initial.settlementRule,
              latest.playerIDs == initial.playerIDs, latest.updatedAt == initial.updatedAt
        else { throw Failure.changed }

        let changedRoster = latest.playerIDs != playerIDs
        let chosen = Set(playerIDs)
        let additions = playerIDs.filter { !latest.playerIDs.contains($0) }
        var rows: [QueryDocumentSnapshot] = []
        var allScores: [QueryDocumentSnapshot] = []
        var history: [(DocumentReference, [String])] = []
        if changedRoster {
            rows = try await roundsRef.getDocuments(source: .server).documents
            for row in rows {
                let round = try row.data(as: GameRound.self)
                guard round.gameRecordID == recordID, round.gameResultID == resultID else { throw Failure.malformed }
                let historicalIDs = round.playerIDs ?? latest.playerIDs
                guard GameResult.validPlayerIDs(historicalIDs),
                      Set(historicalIDs).isSubset(of: Set(latest.playerIDs)) else { throw Failure.malformed }
                // 旧局に欠けたスコアがある場合、予定IDを取り除いて完全に見せかけない。
                guard Set(historicalIDs).isSubset(of: chosen) else { throw Failure.usedPlayer }
                let docs = try await row.reference.collection("scores").getDocuments(source: .server).documents
                var recorded = Set<String>()
                for doc in docs {
                    let score = try FirestoreStorage.decodeScore(doc)
                    guard score.gameRecordID == recordID, score.gameResultID == resultID,
                          score.gameRoundID == row.documentID, !score.playerID.isEmpty,
                          recorded.insert(score.playerID).inserted else { throw Failure.malformed }
                    guard chosen.contains(score.playerID) else { throw Failure.usedPlayer }
                    guard historicalIDs.contains(score.playerID) else { throw Failure.malformed }
                }
                allScores += docs
                if round.playerIDs == nil { history.append((row.reference, historicalIDs)) }
            }
        }

        var fields: [String: Any] = [
            "title": title, "date": Timestamp(date: date), "rate": rate, "basePoints": basePoints,
            "settlementRule": try settlementRule.map { try Firestore.Encoder().encode($0) as Any } ?? FieldValue.delete(),
            "playerIDs": playerIDs, "updatedAt": FieldValue.serverTimestamp()
        ]
        let revision = UUID().uuidString
        if changedRoster { fields["roundWriteRevision"] = revision }
        let writeFields = fields
        let record = recordRef
        let roundRows = rows
        let scoreRows = allScores
        let manifests = history
        let catalogRevision = baselineRecord.data()?["catalogRevision"] as? String ?? ""

        _ = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                let currentRecord = try Self.requireWritable(txn, recordRef: record, uid: uid)
                try Self.requireResult(txn, baseline)
                if changedRoster {
                    guard (currentRecord.data()?["catalogRevision"] as? String ?? "") == catalogRevision else {
                        throw Failure.changed
                    }
                    try Self.requireActivePlayers(txn, record: record, ids: additions)
                    try Self.verify(txn, roundRows)
                    try Self.verify(txn, scoreRows)
                }
                for (ref, historicalIDs) in manifests {
                    txn.updateData(["playerIDs": historicalIDs, "scoreRevision": revision], forDocument: ref)
                }
                txn.updateData(writeFields, forDocument: baseline.reference)
                var recordFields: [String: Any] = ["updatedAt": FieldValue.serverTimestamp()]
                if changedRoster { recordFields["catalogRevision"] = revision }
                txn.updateData(recordFields, forDocument: record)
                return true
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }
    }

    // 局・結果の削除はFirestoreStorageのサーバー専用Callableに移行済み。
}
