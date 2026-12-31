//
//  FirestoreStorage.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import Foundation
import FirebaseAuth
import FirebaseFirestore
import FirebaseFunctions
import FirebaseStorage
import FirebaseCore

/// Firestoreアクセスを集約するストレージ層
final class FirestoreStorage {

    /// Firestoreインスタンス
    private let db = Firestore.firestore()

    /// リスナー不要時に使うダミー実装
    final class NoopListenerRegistration: NSObject, ListenerRegistration {
        /// 解除処理を行わない
        func remove() { /* noop */ }
    }

    /// 現在のユーザーのメンバー情報を必要に応じて作成する
    func ensureCurrentUserMemberExists() async throws {
        guard let user = Auth.auth().currentUser else {
            print("❌ ensureCurrentUserMemberExists: 未ログイン")
            return
        }

        let uid = user.uid
        let ref = db.collection("members").document(uid)

        let snap = try await ref.getDocument()
        if snap.exists { return }

        let fallbackName: String = {
            if let name = user.displayName, !name.isEmpty { return name }
            if let email = user.email, let head = email.split(separator: "@").first {
                return String(head)
            }
            return "ユーザー"
        }()

        let member = Member(
            id: uid,
            name: fallbackName,
            email: user.email,
            iconURL: user.photoURL?.absoluteString,
            iconPath: nil
        )

        try ref.setData(from: member, merge: true)
        print("✅ members/\(uid) を新規作成しました")
    }

    /// メンバー情報を保存する
    func addMember(_ member: Member) async throws {
        guard let user = Auth.auth().currentUser else {
            print("❌ addMember error: 未ログイン")
            return
        }

        let uid = user.uid

        var data = member
        data.id = uid
        if data.email == nil {
            data.email = user.email
        }

        try db.collection("members")
            .document(uid)
            .setData(from: data, merge: true)
    }

    /// 自分のアイコン情報を更新する
    func updateMyMemberIcon(iconURL: String?, iconPath: String?, expectedUID: String) async throws {
        guard let user = Auth.auth().currentUser, user.uid == expectedUID else {
            throw NSError(domain: "MemberIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "対象アカウントが変わりました。再ログインしてください。"])
        }

        let ref = db.collection("members").document(user.uid)

        var data: [String: Any] = [:]

        if let iconURL, !iconURL.isEmpty {
            data["iconURL"] = iconURL
        } else {
            data["iconURL"] = FieldValue.delete()
        }

        if let iconPath, !iconPath.isEmpty {
            data["iconPath"] = iconPath
        } else {
            data["iconPath"] = FieldValue.delete()
        }

        try await ref.setData(data, merge: true)
    }

    /// 記録に必要な表示プロフィールだけを取得する。メールを含む全ユーザー一覧は取得しない。
    func fetchRecordMemberProfiles(recordID: String) async throws -> [Member] {
        let response = try await Functions.functions(region: "asia-northeast2")
            .httpsCallable("getGameRecordMemberProfiles").call(["recordID": recordID])
        guard let payload = response.data as? [String: Any],
              let profiles = payload["profiles"] as? [[String: Any]] else {
            throw NSError(domain: "RecordProfiles", code: 1, userInfo: [NSLocalizedDescriptionKey: "プロフィールを取得できませんでした。"])
        }
        return profiles.compactMap { profile in
            guard let id = profile["id"] as? String, let name = profile["name"] as? String else { return nil }
            return Member(id: id, name: name, email: nil, iconURL: nil,
                          iconPath: ProfileImagePath.validated(profile["iconPath"] as? String, uid: id),
                          avatarID: (profile["avatarID"] as? String).flatMap(PresetAvatar.init(rawValue:))?.rawValue)
        }
    }

    /// 本人プロフィールから固定アバターIDのみ取得する。未登録/旧形式はnil。
    func fetchOwnAvatar() async throws -> PresetAvatar? {
        guard let user = Auth.auth().currentUser else { throw CancellationError() }
        let doc = try await db.collection("members").document(user.uid).getDocument(source: .server)
        try Task.checkCancellation()
        guard Auth.auth().currentUser === user else { throw CancellationError() }
        return (doc.data()?["avatarID"] as? String).flatMap(PresetAvatar.init(rawValue:))
    }

    /// 本人の画像を認証済みStorage SDKだけで読む。旧URLは固定パスの復元にのみ利用。
    func fetchOwnProfileImage() async throws -> Data? {
        guard let user = Auth.auth().currentUser,
              let bucket = FirebaseApp.app()?.options.storageBucket else { throw CancellationError() }
        let document = try await db.collection("members").document(user.uid).getDocument(source: .server)
        try Task.checkCancellation()
        guard Auth.auth().currentUser === user else { throw CancellationError() }
        let member = document.data() ?? [:]
        let path = ProfileImagePath.validated(member["iconPath"] as? String, uid: user.uid)
            ?? ProfileImagePath.path(from: member["iconURL"] as? String, uid: user.uid, bucket: bucket)
            ?? ProfileImagePath.path(from: user.photoURL?.absoluteString, uid: user.uid, bucket: bucket)
        guard let path else { return nil }
        let data = try await Storage.storage().reference().child(path)
            .data(maxSize: Int64(ProfileImagePath.maximumBytes))
        try Task.checkCancellation()
        guard Auth.auth().currentUser === user else { throw CancellationError() }
        return data
    }

    /// 記録単位の所属・申請者確認はサーバー側で行う。URL/パスを送信しない。
    func fetchSharedProfileImage(recordID: String, memberID: String) async throws -> Data? {
        guard let user = Auth.auth().currentUser else { throw CancellationError() }
        let response = try await Functions.functions(region: "asia-northeast2")
            .httpsCallable("getGameRecordMemberProfiles").call(["recordID": recordID, "memberID": memberID])
        try Task.checkCancellation()
        guard Auth.auth().currentUser === user else { throw CancellationError() }
        guard let payload = response.data as? [String: Any],
              let encoded = payload["imageBase64"] as? String,
              encoded.utf8.count <= ((ProfileImagePath.maximumBytes + 2) / 3) * 4,
              let data = Data(base64Encoded: encoded), data.count <= ProfileImagePath.maximumBytes else { return nil }
        return data
    }

    /// メンバーを削除する
    func deleteMember(id: String) async throws {
        try await db.collection("members").document(id).delete()
    }

    /// 対局記録を追加する
    func addGameRecord(_ record: GameRecord) async throws {
        let ref = record.id
            .flatMap { db.collection("gameRecords").document($0) }
            ?? db.collection("gameRecords").document()
        try ref.setData(from: record)
    }

    /// IDトークンのサーバー設定クレームで記録一覧の検索範囲を選択する。
    /// 取得失敗時に通常検索へフォールバックしない。認可自体はサーバー側の Rules が担う。
    private func gameRecordsQuery(for user: User) async throws -> Query {
        guard Auth.auth().currentUser === user else { throw CancellationError() }
        // 有効なSDKキャッシュトークンを再利用し、期限切れ時の更新はSDKに委ねる。
        // 取得不能なら検索を中止する。クレーム変更後のQA認可はサーバー側allowlistでも拒否する。
        let token = try await user.getIDTokenResult()
        try Task.checkCancellation()
        guard Auth.auth().currentUser === user else { throw CancellationError() }
        let scope = try RecordQueryScope(claims: token.claims)
        let query = db.collection("gameRecords").whereField("memberIDs", arrayContains: user.uid)
        switch scope {
        case .normal: return query.whereField("reviewQA", isEqualTo: false)
        case .reviewQA: return query.whereField("reviewQA", isEqualTo: true)
        }
    }

    /// 参加中の対局記録を取得する
    func fetchGameRecords() async throws -> [GameRecord] {
        guard let user = Auth.auth().currentUser else { throw CancellationError() }
        let query = try await gameRecordsQuery(for: user)
        let snap = try await query.getDocuments()
        try Task.checkCancellation()
        guard Auth.auth().currentUser === user else { throw CancellationError() }

        var list = snap.documents.compactMap { try? $0.data(as: GameRecord.self) }

        list.sort { lhs, rhs in
            let lDate = lhs.updatedAt?.dateValue() ?? lhs.date
            let rDate = rhs.updatedAt?.dateValue() ?? rhs.date
            return lDate > rDate
        }

        return list
    }

    /// 対局記録の更新を購読する
    @discardableResult
    func subscribeGameRecords(
        user: User,
        onUpdate: @escaping (Result<(records: [GameRecord], cached: Bool, unreadable: Int), Error>) -> Void
    ) async throws -> ListenerRegistration {
        let query = try await gameRecordsQuery(for: user)
        try Task.checkCancellation()
        guard Auth.auth().currentUser === user else { throw CancellationError() }
        return query
            // 空キャッシュの後でサーバーも0件なら、メタデータだけが変化する。
            .addSnapshotListener(includeMetadataChanges: true) { snap, error in
                guard Auth.auth().currentUser === user else { return }
                if let error {
                    onUpdate(.failure(error))
                    return
                }
                guard let snap else { return }
                // 旧形式などで変換できない記録だけを除き、正常な記録は引き続き表示する。
                let list = snap.documents.compactMap { try? $0.data(as: GameRecord.self) }
                    .sorted { ($0.updatedAt?.dateValue() ?? $0.date) > ($1.updatedAt?.dateValue() ?? $1.date) }
                onUpdate(.success((list, snap.metadata.isFromCache, snap.documents.count - list.count)))
            }
    }

    /// 記録退出・最終退出時の削除はサーバー側のロックとトランザクションに集約する。
    func deleteGameRecord(id: String) async throws {
        _ = try await Functions.functions(region: "asia-northeast2")
            .httpsCallable("leaveGameRecord").call(["recordID": id])
    }

    /// 対局記録の更新日時を更新する
    func gameRecordUpdatedAt(recordID: String) async throws {
        try await db.collection("gameRecords")
            .document(recordID)
            .updateData([
                "updatedAt": FieldValue.serverTimestamp()
            ])
    }

    /// 対局結果を追加する
    func addGameResult(_ result: GameResult, to recordID: String) async throws {
        try await CatalogTransactionStore(recordID: recordID).createResult(result)
    }

    /// 対局結果を取得する
    func fetchGameResults(for recordID: String) async throws -> [GameResult] {
        let snap = try await db.collection("gameRecords")
            .document(recordID)
            .collection("gameResults")
            .order(by: "date", descending: true)
            .getDocuments()
        return snap.documents.compactMap { try? $0.data(as: GameResult.self) }
    }

    /// 対局結果の更新を購読する。失敗・キャッシュ・変換不能を0件と区別する。
    @discardableResult
    func subscribeGameResults(
        for recordID: String,
        user: User,
        onUpdate: @escaping (Result<(results: [GameResult], cached: Bool, unreadable: Int), Error>) -> Void
    ) -> ListenerRegistration {
        guard !recordID.isEmpty else {
            onUpdate(.failure(NSError(domain: "GameResults", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "記録IDがありません。"])))
            return NoopListenerRegistration()
        }

        return db.collection("gameRecords")
            .document(recordID)
            .collection("gameResults")
            .order(by: "date", descending: true)
            .addSnapshotListener(includeMetadataChanges: true) { snap, error in
                guard Auth.auth().currentUser === user else { return }
                if let error {
                    onUpdate(.failure(error))
                    return
                }
                guard let snap else { return }
                let list = snap.documents.compactMap { try? $0.data(as: GameResult.self) }
                let cached = snap.metadata.isFromCache || snap.metadata.hasPendingWrites
                onUpdate(.success((list, cached, snap.documents.count - list.count)))
            }
    }

    /// 対局結果と関連データを削除する
    func deleteGameResult(recordID: String, resultID: String) async throws {
        try await deleteThroughServer("deleteGameResult", payload: ["recordID": recordID, "resultID": resultID])
    }

    /// 親子の全削除は信頼されたサーバーだけに委譲する。応答確認前に成功扱いしない。
    private func deleteThroughServer(_ function: String, payload: [String: String]) async throws {
        guard let current = Auth.auth().currentUser, current.isEmailVerified else {
            throw NSError(domain: "RecordDeletion", code: 1, userInfo: [NSLocalizedDescriptionKey: "ログイン状態を確認してください。"])
        }
        let response = try await Functions.functions(region: "asia-northeast2").httpsCallable(function).call(payload)
        guard Auth.auth().currentUser === current,
              let data = response.data as? [String: Any], data["ok"] as? Bool == true else {
            throw NSError(domain: "RecordDeletion", code: 2, userInfo: [NSLocalizedDescriptionKey: "削除の完了を確認できませんでした。記録一覧を更新してください。"])
        }
    }

    /// プレイヤー一覧の更新を購読する
    @discardableResult
    func subscribePlayers(
        for recordID: String,
        onUpdate: @escaping ([Player]) -> Void
    ) -> ListenerRegistration {

        guard !recordID.isEmpty else {
            onUpdate([])
            return NoopListenerRegistration()
        }

        return db.collection("gameRecords")
            .document(recordID)
            .collection("players")
            .order(by: "name")
            .addSnapshotListener { snap, error in
                if let error {
                    print("❌ subscribePlayers(for:) error:", error)
                    return
                }
                let list = snap?.documents.compactMap { try? $0.data(as: Player.self) } ?? []
                onUpdate(list)
            }
    }

    /// プレイヤーを追加する
    func addPlayer(
        to recordID: String,
        name: String,
        submissionID: String? = nil
    ) async throws -> Player {
        try await CatalogTransactionStore(recordID: recordID).createPlayer(name: name, submissionID: submissionID)
    }

    /// プレイヤー名を更新する
    func updatePlayer(in recordID: String, playerID: String, name: String) async throws {
        try await CatalogTransactionStore(recordID: recordID).renamePlayer(playerID: playerID, name: name)
    }

    /// プレイヤーを退避し、過去のデータ参照を保持する
    func deletePlayer(in recordID: String, playerID: String) async throws {
        try await CatalogTransactionStore(recordID: recordID).archivePlayer(playerID: playerID)
    }

    /// 指定プレイヤーのスコアが存在するかどうか
    func hasScores(
        for recordID: String,
        playerID: String
    ) async throws -> Bool {
        guard !recordID.isEmpty, !playerID.isEmpty else { return false }

        // Rules はクエリの結果を後から絞り込めない。所属記録の直下だけを問い合わせる。
        let record = db.collection("gameRecords").document(recordID)
        let results = try await record.collection("gameResults").getDocuments(source: .server)
        for result in results.documents {
            let rounds = try await result.reference.collection("gameRounds").getDocuments(source: .server)
            for round in rounds.documents {
                let match = try await round.reference.collection("scores")
                    .whereField("playerID", isEqualTo: playerID).limit(to: 1).getDocuments(source: .server)
                if !match.documents.isEmpty { return true }
            }
        }
        return false
    }

    /// ラウンドを追加する
    func addGameRound(_ round: GameRound) async throws {
        let col = db.collection("gameRecords")
            .document(round.gameRecordID)
            .collection("gameResults")
            .document(round.gameResultID)
            .collection("gameRounds")
        let ref = round.id.flatMap { col.document($0) } ?? col.document()
        try ref.setData(from: round)
    }

    /// ラウンド一覧を取得する
    func fetchGameRounds(
        for recordID: String,
        resultID: String
    ) async throws -> [GameRound] {
        let snap = try await db.collection("gameRecords")
            .document(recordID)
            .collection("gameResults")
            .document(resultID)
            .collection("gameRounds")
            .order(by: "roundNumber")
            .getDocuments()
        return snap.documents.compactMap { try? $0.data(as: GameRound.self) }
    }

    /// ラウンド一覧の更新を購読する
    @discardableResult
    func subscribeGameRounds(
        for recordID: String,
        resultID: String,
        onUpdate: @escaping ([GameRound]) -> Void
    ) -> ListenerRegistration {

        guard !recordID.isEmpty, !resultID.isEmpty else {
            onUpdate([])
            return NoopListenerRegistration()
        }

        return db.collection("gameRecords")
            .document(recordID)
            .collection("gameResults")
            .document(resultID)
            .collection("gameRounds")
            .order(by: "roundNumber")
            .addSnapshotListener { snap, error in
                if let error = error {
                    print("Firestore subscribeGameRounds エラー:", error)
                    return
                }
                let list = snap?.documents.compactMap {
                    try? $0.data(as: GameRound.self)
                } ?? []
                onUpdate(list)
            }
    }

    /// ラウンドと関連スコアを削除する
    func deleteGameRound(
        id: String,
        recordID: String,
        resultID: String
    ) async throws {
        try await deleteThroughServer("deleteGameRound", payload: ["recordID": recordID, "resultID": resultID, "roundID": id])
    }

    /// スコアを追加する
    func addScore(_ score: Score) async throws {
        let col = db.collection("gameRecords")
            .document(score.gameRecordID)
            .collection("gameResults")
            .document(score.gameResultID)
            .collection("gameRounds")
            .document(score.gameRoundID)
            .collection("scores")
        let ref = score.id.flatMap { col.document($0) } ?? col.document()
        try ref.setData(from: score)
    }

    /// 旧形式で欠けている任意の更新日時だけを、読み取り時に補う。
    /// 必須項目や不正値は置き換えず、Firestoreにも書き戻さない。
    static func decodeScore(_ document: QueryDocumentSnapshot) throws -> Score {
        var data = document.data()
        if data["updatedAt"] == nil { data["updatedAt"] = NSNull() }
        return try Firestore.Decoder().decode(Score.self, from: data, in: document.reference)
    }

    /// スコア一覧を取得する
    func fetchScores(
        for recordID: String,
        resultID: String,
        roundID: String
    ) async throws -> [Score] {
        let snap = try await db.collection("gameRecords")
            .document(recordID)
            .collection("gameResults")
            .document(resultID)
            .collection("gameRounds")
            .document(roundID)
            .collection("scores")
            .getDocuments()
        return try snap.documents.map(Self.decodeScore)
    }

    /// スコア一覧の更新を購読する
    @discardableResult
    func subscribeScores(
        for recordID: String,
        resultID: String,
        roundID: String,
        onInvalid: (() -> Void)? = nil,
        onUpdate: @escaping ([Score]) -> Void
    ) -> ListenerRegistration {

        guard !recordID.isEmpty, !resultID.isEmpty, !roundID.isEmpty else {
            onUpdate([])
            return NoopListenerRegistration()
        }

        return db.collection("gameRecords")
            .document(recordID)
            .collection("gameResults")
            .document(resultID)
            .collection("gameRounds")
            .document(roundID)
            .collection("scores")
            .addSnapshotListener { snap, error in
                if let error = error {
                    print("Firestore subscribeScores エラー:", error)
                    onInvalid?()
                    return
                }
                guard let snap else { onInvalid?(); return }
                do {
                    onUpdate(try snap.documents.map(Self.decodeScore))
                } catch {
                    // 不正な必須項目を0点や欠席に変更せず、集計画面に無効状態を伝える。
                    print("Firestore subscribeScores decode error:", error)
                    onInvalid?()
                }
            }
    }

    /// スコアを削除する
    func deleteScore(
        id: String,
        recordID: String,
        resultID: String,
        roundID: String
    ) async throws {
        try await db.collection("gameRecords")
            .document(recordID)
            .collection("gameResults")
            .document(resultID)
            .collection("gameRounds")
            .document(roundID)
            .collection("scores")
            .document(id)
            .delete()
    }
}

extension FirestoreStorage {
    /// 統計画面を開いたときに、この記録の成績だけを日付順に集計する。
    func fetchPlayerStatistics(for recordID: String) async throws -> (players: [PlayerStatistics], excluded: Int) {
        let record = db.collection("gameRecords").document(recordID)
        let players = try await record.collection("players").getDocuments()
        var names: [String: String] = [:]
        for doc in players.documents {
            names[doc.documentID] = try doc.data(as: Player.self).name
        }
        // 前回までの累計に加算するため、対局結果は古い順に処理する。
        let results = try await record.collection("gameResults").order(by: "date").getDocuments()
        var stats: [String: PlayerStatistics] = [:]
        var excluded = 0
        for doc in results.documents {
            try Task.checkCancellation()
            let result = try doc.data(as: GameResult.self)
            let rounds = try await doc.reference.collection("gameRounds").getDocuments()
            // 同じ対局内では局の取得順が順位や合計点に影響しない。
            // 対局単位で読み込み、全局の通信が直列になるのを避ける。
            var models: [(GameRound, DocumentReference)] = []
            for row in rounds.documents {
                if let model = try? row.data(as: GameRound.self),
                   model.gameRecordID == recordID, model.gameResultID == doc.documentID {
                    models.append((model, row.reference))
                } else {
                    excluded += 1
                }
            }
            let scores = try await withThrowingTaskGroup(of: (GameRound, QuerySnapshot).self) { group in
                for (model, reference) in models {
                    let ref = reference.collection("scores")
                    group.addTask {
                        try Task.checkCancellation()
                        return (model, try await ref.getDocuments(source: .server))
                    }
                }
                var values: [RoundScoreSnapshot] = []
                for try await (model, snap) in group {
                    // 変換不能な局も除外数として残し、他の有効局の統計は継続する。
                    let scores = (try? snap.documents.map(Self.decodeScore)) ?? []
                    values.append(RoundScoreSnapshot(expectedPlayerIDs: model.playerIDs, roundID: model.id, scores: scores))
                }
                return values
            }
            excluded += PlayerStatistics.append(result, rounds: scores, names: names, to: &stats)
        }
        // 初期表示は累計収支が最大の人。同額・同名でも再読み込みで順序が変わらないようIDまで比較する。
        let sorted = stats.values.sorted {
            if $0.total != $1.total { return $0.total > $1.total }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.id < $1.id
        }
        return (sorted, excluded)
    }
}
