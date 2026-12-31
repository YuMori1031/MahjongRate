//
//  StorageViewModel.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import Foundation
import Combine
import FirebaseAuth
import FirebaseFirestore
import FirebaseFunctions

/// Firestoreのデータ購読と操作をまとめるViewModel
@MainActor
final class StorageViewModel: ObservableObject {
    /// 共有インスタンス
    static let shared = StorageViewModel()

    /// Firestoreアクセス層
    private let service = FirestoreStorage()
    private var listeners: [ListenerRegistration] = []
    private var myGameRecordsListener: ListenerRegistration? = nil
    private var myGameRecordsTask: Task<Void, Never>?
    private var gameResultsListener: ListenerRegistration?
    private var gameResultScope = GameResultObservationScope()
    private var memberFetchTask: Task<Void, Never>?
    @Published private(set) var memberProfilesLoad = MemberProfilesLoadState()

    /// メンバー一覧
    @Published var members: [Member] = []
    /// 対局記録一覧
    @Published var gameRecords: [GameRecord] = []
    /// 対局結果一覧
    @Published var gameResults: [GameResult] = []
    /// ラウンド一覧
    @Published var gameRounds: [GameRound] = []
    /// スコア一覧
    @Published var scores: [Score] = []
    enum RecordsState: Equatable {
        case loading, cached, confirmed, failed
        case unreadable(Int)
    }
    @Published private(set) var recordsState: RecordsState = .loading
    @Published private(set) var gameResultsState: RecordsState = .loading
    @Published var leaveOperationFailed = false
    private var subscription = UUID()

    /// 月別にグルーピングした対局記録
    var groupedRecords: [String: [GameRecord]] {
        Dictionary(grouping: gameRecords) { record in
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy年MM月"
            let baseDate = record.updatedAt?.dateValue() ?? record.date
            return formatter.string(from: baseDate)
        }
    }

    private init() {}

    deinit {
        listeners.forEach { $0.remove() }
        memberFetchTask?.cancel()
        myGameRecordsTask?.cancel()
        myGameRecordsListener?.remove()
        gameResultsListener?.remove()
    }

    /// 監視と保持データを初期化する
    func reset() {
        listeners.forEach { $0.remove() }
        listeners.removeAll()

        stopMyGameRecords()
        memberFetchTask?.cancel()
        memberFetchTask = nil
        memberProfilesLoad.reset()
        members = []
        stopGameResults()
        gameRounds = []
        scores = []
    }

    /// 所属記録と管理者が確認できる申請者の表示情報だけを読み込む。
    func startMembers(for recordID: String) {
        memberFetchTask?.cancel()
        members = []
        let token = memberProfilesLoad.begin(recordID: recordID)
        guard let user = Auth.auth().currentUser else {
            memberProfilesLoad.complete(recordID: recordID, token: token, succeeded: false,
                                        sameSession: true, cancelled: false)
            return
        }
        memberFetchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await service.fetchRecordMemberProfiles(recordID: recordID)
                guard memberProfilesLoad.complete(recordID: recordID, token: token, succeeded: true,
                          sameSession: Auth.auth().currentUser === user, cancelled: Task.isCancelled) else { return }
                members = list
            } catch {
                guard memberProfilesLoad.complete(recordID: recordID, token: token, succeeded: false,
                          sameSession: Auth.auth().currentUser === user, cancelled: Task.isCancelled) else { return }
                members = []
                let failure = error as NSError
                print("参加プロフィール取得失敗", failure.domain, failure.code)
            }
        }
    }

    /// メンバーを追加する
    func addMember(name: String) {
        let m = Member(
            id: nil,
            name: name,
            email: nil,
            iconURL: nil
        )
        Task {
            do {
                try await service.addMember(m)
            } catch {
                print("❌ addMember error:", error)
            }
        }
    }

    /// メンバーを削除する
    func deleteMember(id: String) {
        Task {
            do {
                try await service.deleteMember(id: id)
            } catch {
                print("❌ deleteMember error:", error)
            }
        }
    }

    /// 自分の対局記録の購読を開始する
    func startMyGameRecords() {
        stopMyGameRecords()
        guard let user = Auth.auth().currentUser else {
            recordsState = .failed
            return
        }
        let token = subscription
        myGameRecordsTask = Task { [weak self] in
            do {
                guard let self else { return }
                let listener = try await service.subscribeGameRecords(user: user) { [weak self] result in
                    Task { @MainActor in
                        guard let self, self.subscription == token,
                              Auth.auth().currentUser === user else { return }
                        switch result {
                        case .success(let (records, cached, unreadable)):
                            self.gameRecords = records
                            // 全件の変換に失敗しても、サーバーで0件と確認した扱いにはしない。
                            if unreadable > 0 {
                                self.recordsState = .unreadable(unreadable)
                            } else {
                                self.recordsState = cached ? .cached : .confirmed
                            }
                        case .failure(let error):
                            self.failGameRecords(error)
                        }
                    }
                }
                // トークン確認中のログアウト・再購読で不要になったリスナーも解除する。
                guard !Task.isCancelled, subscription == token,
                      Auth.auth().currentUser === user else {
                    listener.remove()
                    return
                }
                myGameRecordsListener = listener
            } catch {
                guard let self, !Task.isCancelled, self.subscription == token,
                      Auth.auth().currentUser === user else { return }
                self.failGameRecords(error)
            }
        }
    }

    private func failGameRecords(_ error: Error) {
        let failure = error as NSError
        print("記録一覧の取得に失敗", failure.domain, failure.code)
        gameRecords = []
        recordsState = .failed
    }

    func stopMyGameRecords() {
        // remove後に届く旧セッションの通知も破棄する。
        subscription = UUID()
        myGameRecordsTask?.cancel()
        myGameRecordsTask = nil
        myGameRecordsListener?.remove()
        myGameRecordsListener = nil
        gameRecords = []
        recordsState = .loading
    }

    /// 招待コードの確保・記録作成はサーバーで一括処理する。成功通知まで画面を閉じない。
    func addGameRecord(date: Date, title: String, description: String? = nil, requestID: UUID) async throws {
        _ = try await Functions.functions(region: "asia-northeast2")
            .httpsCallable("createGameRecord").call([
                "title": title, "description": description ?? "",
                "date": date.timeIntervalSince1970 * 1000,
                "requestID": requestID.uuidString
            ])
    }

    /// 対局記録を退会または削除する
    func leaveOrDeleteGameRecord(_ record: GameRecord) {
        Task {
            do {
                try await leaveOrDeleteGameRecordAsync(record)
            } catch {
                print("❌ leaveOrDeleteGameRecord error:", error)
                leaveOperationFailed = true
            }
        }
    }

    /// 対局記録を退会または削除する
    private func leaveOrDeleteGameRecordAsync(_ record: GameRecord) async throws {
        guard Auth.auth().currentUser != nil else {
            print("❌ leaveOrDeleteGameRecord: 未ログイン")
            return
        }
        guard let recordID = record.id else {
            print("❌ leaveOrDeleteGameRecord: record に id がありません")
            return
        }

        _ = try await Functions.functions(region: "asia-northeast2")
            .httpsCallable("leaveGameRecord")
            .call(["recordID": recordID])
    }

    /// 招待コードによる申請はサーバーで照合し、承認前に記録本文へアクセスしない。
    func joinGameRecord(byInviteCode code: String) async throws {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await Functions.functions(region: "asia-northeast2")
                .httpsCallable("requestGameRecordJoin").call(["code": trimmed])
        } catch {
            let failure = error as NSError
            if failure.domain == FunctionsErrorDomain && failure.code == FunctionsErrorCode.notFound.rawValue {
                throw JoinError.notFound
            }
            throw error
        }
    }

    /// 参加エラー種別
    enum JoinError: Error {
        case notFound
    }

    /// 現在の記録・アカウントに対応する結果だけを表示と件数判定に渡す。
    func gameResults(for recordID: String?) -> [GameResult] {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return gameResults }
        #endif
        guard let recordID, let user = Auth.auth().currentUser, user.isEmailVerified,
              gameResultScope.isCurrent(recordID: recordID, uid: user.uid) else { return [] }
        return gameResults
    }

    func gameResultsState(for recordID: String?) -> RecordsState {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return .confirmed }
        #endif
        guard let recordID, let user = Auth.auth().currentUser, user.isEmailVerified,
              gameResultScope.isCurrent(recordID: recordID, uid: user.uid) else { return .loading }
        return gameResultsState
    }

    /// 同じ記録の詳細と結果画面では1つの購読を共有する。
    func startGameResults(for recordID: String, retry: Bool = false) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return }
        #endif
        guard !recordID.isEmpty, let user = Auth.auth().currentUser, user.isEmailVerified else {
            stopGameResults()
            gameResultsState = .failed
            return
        }
        if !retry, gameResultsListener != nil, gameResultsState != .failed,
           gameResultScope.isCurrent(recordID: recordID, uid: user.uid) { return }

        stopGameResults()
        let generation = gameResultScope.begin(recordID: recordID, uid: user.uid)
        gameResultsListener = service.subscribeGameResults(for: recordID, user: user) { [weak self] result in
            Task { @MainActor in
                guard let self, Auth.auth().currentUser === user,
                      self.gameResultScope.accepts(recordID: recordID, uid: user.uid, generation: generation) else { return }
                switch result {
                case .success(let (results, cached, unreadable)):
                    self.gameResults = results
                    self.gameResultsState = unreadable > 0 ? .unreadable(unreadable) : (cached ? .cached : .confirmed)
                case .failure(let error):
                    let failure = error as NSError
                    print("対局結果の取得に失敗", failure.domain, failure.code)
                    self.gameResults = []
                    self.gameResultsState = .failed
                }
            }
        }
    }

    private func stopGameResults() {
        gameResultScope.reset()
        gameResultsListener?.remove()
        gameResultsListener = nil
        gameResults = []
        gameResultsState = .loading
    }

    /// 対局結果を追加する
    func addGameResult(
        date: Date,
        title: String,
        rate: Double,
        basePoints: Int,
        settlementRule: SettlementRule?,
        recordID: String,
        playerIDs: [String],
        submissionID: String
    ) async throws {
        let result = GameResult(
            id: submissionID,
            gameRecordID: recordID,
            date: date,
            title: title,
            rate: rate,
            basePoints: basePoints,
            settlementRule: settlementRule,
            playerIDs: playerIDs,
            updatedAt: nil
        )
        try await service.addGameResult(result, to: recordID)
    }

    /// 対局結果を削除する
    func deleteGameResult(resultID: String, recordID: String) {
        Task {
            do {
                try await service.deleteGameResult(recordID: recordID, resultID: resultID)
            } catch {
                print("❌ deleteGameResult error:", error)
            }
        }
    }

    /// ラウンドの購読を開始する
    func startGameRounds(recordID: String, resultID: String) {
        Task {
            do {
                gameRounds = try await service.fetchGameRounds(for: recordID, resultID: resultID)
            } catch {
                print("❌ fetchGameRounds error:", error)
            }
        }
        let sub = service.subscribeGameRounds(for: recordID, resultID: resultID) { [weak self] updated in
            Task { @MainActor in
                self?.gameRounds = updated
            }
        }
        listeners.append(sub)
    }

    /// ラウンドを追加する
    func addGameRound(roundNumber: Int,
                      recordID: String,
                      resultID: String) {
        let round = GameRound(
            id: nil,
            gameRecordID: recordID,
            gameResultID: resultID,
            roundNumber: roundNumber
        )
        Task {
            do {
                try await service.addGameRound(round)
            } catch {
                print("❌ addGameRound error:", error)
            }
        }
    }

    /// ラウンドを削除する
    func deleteGameRound(id: String,
                         recordID: String,
                         resultID: String) {
        Task {
            do {
                try await service.deleteGameRound(
                    id: id,
                    recordID: recordID,
                    resultID: resultID
                )
            } catch {
                print("❌ deleteGameRound error:", error)
            }
        }
    }

    /// スコアの購読を開始する
    func startScores(recordID: String,
                     resultID: String,
                     roundID: String) {
        Task {
            do {
                scores = try await service.fetchScores(
                    for: recordID,
                    resultID: resultID,
                    roundID: roundID
                )
            } catch {
                print("❌ fetchScores error:", error)
            }
        }
        let sub = service.subscribeScores(
            for: recordID,
            resultID: resultID,
            roundID: roundID
        ) { [weak self] updated in
            Task { @MainActor in
                self?.scores = updated
            }
        }
        listeners.append(sub)
    }

    /// スコアを追加する
    func addScore(playerID: String,
                  points: Int,
                  isResting: Bool,
                  recordID: String,
                  resultID: String,
                  roundID: String) {
        let score = Score(
            id: nil,
            gameRecordID: recordID,
            gameResultID: resultID,
            gameRoundID: roundID,
            playerID: playerID,
            points: points,
            isResting: isResting,
            updatedAt: nil
        )
        Task {
            do {
                try await service.addScore(score)
            } catch {
                print("❌ addScore error:", error)
            }
        }
    }

    /// スコアを削除する
    func deleteScore(id: String,
                     recordID: String,
                     resultID: String,
                     roundID: String) {
        Task {
            do {
                try await service.deleteScore(
                    id: id,
                    recordID: recordID,
                    resultID: resultID,
                    roundID: roundID
                )
            } catch {
                print("❌ deleteScore error:", error)
            }
        }
    }
}
