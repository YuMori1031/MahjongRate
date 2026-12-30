//
//  CatalogTransactionStore.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import FirebaseAuth
import FirebaseFirestore

/// プレイヤー台帳と対局結果の新規作成を、記録単位のrevisionで直列化する。
/// 一覧取得はサーバーから行い、書き込み前にトランザクション内で
/// 親のrevisionと参照先の存在を確認する。書き込み完了まで成功扱いにしない。
struct CatalogTransactionStore {
    enum Failure: LocalizedError {
        case invalid, unauthorized, changed, duplicate, playerLimit, resultLimit
        case missingPlayer, referenced, alreadySaved

        var errorDescription: String? {
            switch self {
            case .invalid: return "入力内容を確認してください。名前・タイトルは200文字以内です。"
            case .unauthorized: return "この記録を編集できません。"
            case .changed: return "ほかの端末で記録が変更されました。最新情報を確認し、再度保存してください。"
            case .duplicate: return "同じ名前のプレイヤーがすでに存在します。"
            case .playerLimit: return "プレイヤーは最大10人まで登録できます。"
            case .resultLimit: return "対局結果は最大100件まで登録できます。"
            case .missingPlayer: return "選択したプレイヤーが見つからないか、削除されています。選択内容を確認してください。"
            case .referenced: return "このプレイヤーは対局結果またはスコアで使用されています。関連する対局結果を確認してください。"
            case .alreadySaved: return "この保存操作はすでに完了している可能性があります。記録一覧を確認してください。"
            }
        }
    }

    let recordID: String
    private var db: Firestore { Firestore.firestore() }
    private var record: DocumentReference { db.collection("gameRecords").document(recordID) }
    private var players: CollectionReference { record.collection("players") }
    private var results: CollectionReference { record.collection("gameResults") }

    static func validText(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.count <= 200
    }

    private static func revision(_ snapshot: DocumentSnapshot, uid: String) throws -> String {
        guard snapshot.exists, let data = snapshot.data(),
              let members = data["memberIDs"] as? [String], members.contains(uid),
              data["deletingBy"] == nil else { throw Failure.unauthorized }
        if let raw = data["catalogRevision"] {
            guard let revision = raw as? String else { throw Failure.changed }
            return revision
        }
        return "" // 旧形式にrevisionは存在しない。
    }

    private func identity() throws -> String {
        guard !recordID.isEmpty, let uid = Auth.auth().currentUser?.uid else {
            throw Failure.unauthorized
        }
        return uid
    }

    private static func active(_ snapshot: DocumentSnapshot) throws -> Bool {
        guard snapshot.exists, let data = snapshot.data() else { return false }
        guard data["name"] is String else { throw Failure.missingPlayer }
        if let archived = data["archived"] {
            guard let value = archived as? Bool else { throw Failure.missingPlayer }
            return !value
        }
        return true
    }

    private static func sameResult(_ current: GameResult, _ requested: GameResult, uid: String) -> Bool {
        ResultAuthorPolicy.matchesRecordedAuthor(current.createdBy, uid: uid)
            && current.gameRecordID == requested.gameRecordID
            && current.title == requested.title
            && abs(current.date.timeIntervalSince(requested.date)) < 0.001
            && current.rate == requested.rate
            && current.basePoints == requested.basePoints
            && current.settlementRule == requested.settlementRule
            && current.playerIDs == requested.playerIDs
    }

    /// 同じ画面からの再試行は同一のドキュメントIDを使う。
    /// 一度確定した内容が一致する場合は、データを上書きせず成功として扱う。
    func createResult(_ requested: GameResult) async throws {
        let uid = try identity()
        try ContentSafety.require(requested.title)
        guard requested.gameRecordID == recordID,
              Self.validText(requested.title),
              requested.hasValidCalculationSettings,
              requested.playerIDs.allSatisfy({ $0.unicodeScalars.count <= 128 && $0 != "." && $0 != ".." }) else {
            throw Failure.invalid
        }
        if let rule = requested.settlementRule,
           !rule.isValid || requested.playerIDs.count < rule.seats { throw Failure.invalid }

        let parent = record
        let resultRef = requested.id.map { results.document($0) } ?? results.document()
        let playerRefs = requested.playerIDs.map { players.document($0) }
        let baseline = try Self.revision(try await parent.getDocument(source: .server), uid: uid)
        let resultCount = try await results.getDocuments(source: .server).documents.count
        let revision = UUID().uuidString
        let encoded = try Firestore.Encoder().encode(requested)

        _ = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                let latestRevision = try Self.revision(try txn.getDocument(parent), uid: uid)
                let current = try txn.getDocument(resultRef)
                if current.exists {
                    guard Self.sameResult(try current.data(as: GameResult.self), requested, uid: uid) else {
                        throw Failure.alreadySaved
                    }
                    return true
                }
                guard latestRevision == baseline else { throw Failure.changed }
                guard resultCount < 100 else { throw Failure.resultLimit }
                for player in playerRefs {
                    guard try Self.active(txn.getDocument(player)) else { throw Failure.missingPlayer }
                }
                var fields = encoded
                // 呼出元の任意入力ではなく、現在の認証UIDのみを新規記録に確定する。
                fields["createdBy"] = uid
                fields["updatedAt"] = FieldValue.serverTimestamp()
                txn.setData(fields, forDocument: resultRef)
                txn.updateData(["catalogRevision": revision, "updatedAt": FieldValue.serverTimestamp()], forDocument: parent)
                return true
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }
    }

    func createPlayer(name: String, submissionID: String?) async throws -> Player {
        let uid = try identity()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try ContentSafety.require(trimmed)
        guard Self.validText(trimmed) else { throw Failure.invalid }
        let parent = record
        let playerRef = submissionID.map { players.document($0) } ?? players.document()
        let baseline = try Self.revision(try await parent.getDocument(source: .server), uid: uid)
        let activePlayers = try await players.getDocuments(source: .server).documents.filter(Self.active)
        let revision = UUID().uuidString
        let model = Player(id: playerRef.documentID, name: trimmed)
        let encoded = try Firestore.Encoder().encode(model)
        _ = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                let latestRevision = try Self.revision(try txn.getDocument(parent), uid: uid)
                let current = try txn.getDocument(playerRef)
                if current.exists {
                    guard try Self.active(current), current.data()?["name"] as? String == trimmed else {
                        throw Failure.alreadySaved
                    }
                    return true
                }
                guard latestRevision == baseline else { throw Failure.changed }
                guard activePlayers.count < 10 else { throw Failure.playerLimit }
                guard !activePlayers.contains(where: { $0.data()["name"] as? String == trimmed }) else {
                    throw Failure.duplicate
                }
                txn.setData(encoded, forDocument: playerRef)
                txn.updateData(["catalogRevision": revision], forDocument: parent)
                return true
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }
        return model
    }

    func renamePlayer(playerID: String, name: String) async throws {
        let uid = try identity()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !playerID.isEmpty, Self.validText(trimmed) else { throw Failure.invalid }
        try ContentSafety.require(trimmed)
        let parent = record
        let player = players.document(playerID)
        let baseline = try Self.revision(try await parent.getDocument(source: .server), uid: uid)
        let activePlayers = try await players.getDocuments(source: .server).documents.filter(Self.active)
        let revision = UUID().uuidString
        _ = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                guard try Self.revision(txn.getDocument(parent), uid: uid) == baseline else { throw Failure.changed }
                let original = try txn.getDocument(player)
                guard original.exists else { throw Failure.missingPlayer }
                let isActive = try Self.active(original)
                guard !isActive || !activePlayers.contains(where: { $0.documentID != playerID && $0.data()["name"] as? String == trimmed }) else {
                    throw Failure.duplicate
                }
                txn.updateData(["name": trimmed], forDocument: player)
                txn.updateData(["catalogRevision": revision], forDocument: parent)
                return true
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }
    }

    /// 使用中のプレイヤーは削除できない。さらに物理削除をやめ、古い参照の
    /// 表示名も失わないようにする。同時作成と競合したらrevisionで拒否する。
    func archivePlayer(playerID: String) async throws {
        let uid = try identity()
        guard !playerID.isEmpty else { throw Failure.invalid }
        let parent = record
        let player = players.document(playerID)
        let baseline = try Self.revision(try await parent.getDocument(source: .server), uid: uid)
        let current = try await player.getDocument(source: .server)
        guard current.exists else { throw Failure.missingPlayer }
        if !(try Self.active(current)) { return }
        let references = try await results.whereField("playerIDs", arrayContains: playerID)
            .limit(to: 1).getDocuments(source: .server)
        guard references.documents.isEmpty else { throw Failure.referenced }
        let hasScores = try await FirestoreStorage().hasScores(for: recordID, playerID: playerID)
        guard !hasScores else {
            throw Failure.referenced
        }
        let revision = UUID().uuidString
        _ = try await db.runTransaction { txn, errorPointer -> Any? in
            do {
                guard try Self.revision(txn.getDocument(parent), uid: uid) == baseline else { throw Failure.changed }
                let current = try txn.getDocument(player)
                guard current.exists else { throw Failure.missingPlayer }
                if !(try Self.active(current)) { return true }
                txn.updateData(["archived": true], forDocument: player)
                txn.updateData(["catalogRevision": revision], forDocument: parent)
                return true
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }
    }
}
