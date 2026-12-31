//
//  GameSessionListView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/04.
//

import SwiftUI
import FirebaseAuth
import FirebaseFirestore

/// 対局結果の一覧を表示する画面
struct GameSessionListView: View {
    /// 表示対象のゲーム記録
    let record: GameRecord

    /// データ購読を担当する共有ViewModel
    @StateObject private var vm = StorageViewModel.shared

    /// 対局追加シートの表示状態
    @State private var isShowingAddSession: Bool = false

    /// 削除対象として保持する対局
    @State private var pendingDeleteSession: GameResult? = nil
    /// 削除確認ダイアログの表示状態
    @State private var isShowingDeleteConfirm: Bool = false
    @State private var sessionDeletionError: String?
    @State private var isDeletingSession = false
    /// 対局結果上限アラート表示状態
    @State private var isShowingSessionLimitAlert: Bool = false
    @State private var searchText = ""
    @State private var isSearchPresented = false
    @State private var sortOrder: LocalListSortOrder = .newestFirst
    @State private var isShowingSortMenu = false

    /// 記録に所属する全プレイヤー
    @State private var allPlayers: [Player] = []
    /// プレイヤー一覧の購読
    @State private var playersListener: ListenerRegistration? = nil
    /// 対局ごとの局数
    @State private var roundCounts: [String: Int] = [:]
    /// 対局ごとの局数購読
    @State private var roundCountListeners: [String: ListenerRegistration] = [:]

    /// プレイヤーIDからプレイヤーを引く辞書
    private var playerByID: [String: Player] {
        Dictionary(uniqueKeysWithValues: allPlayers.compactMap { p in
            guard let id = p.id else { return nil }
            return (id, p)
        })
    }

    /// Firestore の読み書きを行う窓口
    private let storage = FirestoreStorage()

    /// ログイン中のユーザーID
    @ObservedObject private var auth = AuthViewModel.shared
    private var myUID: String? { auth.verifiedRecordUID }
    private var currentRecord: GameRecord? {
        guard let recordID = record.id else { return nil }
        return vm.gameRecords.first { $0.id == recordID }
    }
    private var canDeleteSessions: Bool {
        RecordPermissions.isOwner(verifiedUID: myUID, owner: currentRecord?.createdBy, memberIDs: currentRecord?.memberIDs ?? [])
    }

    /// 参加中メンバーは対局結果を追加できる。編集・削除は管理者または作成者の規則に従う。
    private var canManageSessions: Bool {
        RecordPermissions.isMember(verifiedUID: myUID, memberIDs: currentRecord?.memberIDs ?? [])
    }

    /// 対局結果数の上限に達しているか
    private var currentResults: [GameResult] { vm.gameResults(for: record.id) }
    private var resultsState: StorageViewModel.RecordsState { vm.gameResultsState(for: record.id) }
    private var hasReachedSessionLimit: Bool {
        currentResults.count >= 100
    }


    /// 対局結果一覧のルートビュー
    var body: some View {
        sessionList
        .searchable(text: $searchText, isPresented: $isSearchPresented,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "タイトル・日付・プレイヤーで検索")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !currentResults.isEmpty {
                    Button { isShowingSortMenu = true } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel("対局結果を並べ替え")
                        .accessibilityValue(sortOrder.label)
                }
                Button {
                    guard canManageSessions else { return }
                    if hasReachedSessionLimit { isShowingSessionLimitAlert = true }
                    else { isShowingAddSession = true }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("対局結果を追加")
                .disabled(!canManageSessions)
                AppMenuButton()
            }
        }
        .navigationTitle("対局結果")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("対局結果の並べ替え", isPresented: $isShowingSortMenu, titleVisibility: .visible) {
            ForEach(LocalListSortOrder.allCases, id: \.self) { order in
                Button(order.label + (sortOrder == order ? "（選択中）" : "")) {
                    sortOrder = order
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("対局日またはタイトルで並べ替えます。")
        }
        .task {
            if let id = record.id {
                vm.startGameResults(for: id)
            }

            startPlayersListenerIfNeeded()
            startRoundCountListenersIfNeeded()
        }
        .onDisappear {
            playersListener?.remove()
            playersListener = nil
            for (_, listener) in roundCountListeners {
                listener.remove()
            }
            roundCountListeners.removeAll()
        }
        .onChange(of: currentResults.map { $0.id ?? "" }) { _, _ in
            startRoundCountListenersIfNeeded()
        }
        .sheet(isPresented: $isShowingAddSession) {
            if let id = record.id {
                NavigationStack {
                    AddGameSessionView(recordID: id)
                }
            } else {
                NavigationStack {
                    Text("recordID が取得できませんでした。")
                        .foregroundColor(.secondary)
                        .navigationTitle("エラー")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .alert(
            "この対局結果を削除しますか？",
            isPresented: $isShowingDeleteConfirm,
            presenting: pendingDeleteSession
        ) { session in
            Button("キャンセル", role: .cancel) { }
            Button("削除", role: .destructive) {
                Task { await deleteSession(session) }
            }
        } message: { session in
            Text("「\(session.title)」を削除します。")
        }
        .alert("削除を完了できませんでした", isPresented: Binding(
            get: { sessionDeletionError != nil },
            set: { if !$0 { sessionDeletionError = nil } }
        )) {
            Button("OK", role: .cancel) { sessionDeletionError = nil }
        } message: {
            Text(sessionDeletionError ?? "通信状況と管理者権限をご確認ください。")
        }
        .alert("上限に達しました", isPresented: $isShowingSessionLimitAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("対局結果は最大100件まで登録できます。")
        }
    }

    /// 通信失敗、空キャッシュ、登録なし、検索での不一致を区別して表示する。
    @ViewBuilder
    private var sessionList: some View {
        if resultsState == .loading {
            ProgressView("読み込み中…")
        } else if resultsState == .failed || (resultsState == .cached && currentResults.isEmpty) {
            ContentUnavailableView {
                Label(resultsState == .failed ? "対局結果を取得できません" : "サーバーに確認中…",
                      systemImage: "arrow.triangle.2.circlepath")
            } description: {
                Text("通信環境を確認してください。")
            } actions: {
                Button("再試行") { retryResults() }
            }
        } else if currentResults.isEmpty, case .unreadable(let count) = resultsState {
            ContentUnavailableView {
                Label("対局結果を読み込めません", systemImage: "exclamationmark.triangle")
            } actions: {
                unreadableNotice(count)
            }
        } else {
            List {
                if case .unreadable(let count) = resultsState {
                    unreadableNotice(count)
                }
                if currentResults.isEmpty {
                    Section {
                        Text("まだ対局結果がありません。\n右上の ＋ ボタンから追加してください。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.leading)
                            .padding(.vertical, 8)
                    }
                } else {
                    let sessions = sortedSessions
                    if sessions.isEmpty {
                        Section {
                            ContentUnavailableView {
                                Label(resultsState == .confirmed ? "一致する対局結果がありません" : "取得済みの対局結果に一致するものがありません",
                                      systemImage: "magnifyingglass")
                            } description: {
                                Text("検索条件をご確認ください。")
                            } actions: {
                                Button("検索をクリア") { searchText = "" }
                            }
                        }
                    } else if sortOrder.groupsByMonth {
                        let groups = Dictionary(grouping: sessions) { LocalListQuery.monthKey(for: $0.date) }
                        let keys = groups.keys.sorted { sortOrder == .newestFirst ? $0 > $1 : $0 < $1 }
                        ForEach(keys, id: \.self) { key in
                            Section(header: Text(key)) {
                                ForEach(groups[key] ?? []) { session in
                                    sessionRow(session)
                                }
                            }
                        }
                    } else {
                        ForEach(sessions) { session in
                            sessionRow(session)
                        }
                    }
                }
            }
        }
    }

    private func retryResults() {
        if let recordID = record.id { vm.startGameResults(for: recordID, retry: true) }
    }

    private func unreadableNotice(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(count)件の対局結果を読み込めませんでした。")
                .font(.subheadline)
            Button("再試行") { retryResults() }
                .buttonStyle(.bordered)
        }
    }

    /// 対局の1行表示を作る
    private func sessionRow(_ session: GameResult) -> some View {
        NavigationLink {
            if let recordID = record.id, let resultID = session.id {
                GameResultDetailView(
                    recordID: recordID,
                    resultID: resultID,
                    initialTitle: session.title
                )
            } else {
                Text("ID が取得できませんでした。")
                    .foregroundColor(.secondary)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(session.title)
                    .font(.body)

                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .foregroundColor(.blue)
                        .font(.caption2)
                    Text("\(session.date, formatter: DateFormatter.japaneseLongFormat)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 92), spacing: 6, alignment: .leading)],
                    alignment: .leading,
                    spacing: 6
                ) {
                    infoPill(
                        icon: "person.2.fill",
                        text: "登録 \(session.playerIDs.count)人"
                    )
                    infoPill(
                        icon: "list.number",
                        text: "対局数 \(roundCountText(for: session))"
                    )
                }
            }
            .padding(.vertical, 6)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                guard canDeleteSessions else { return }
                pendingDeleteSession = session
                isShowingDeleteConfirm = true
            } label: {
                Label("削除（管理者）", systemImage: "trash")
            }
            .tint(.red)
            .disabled(!canDeleteSessions)
        }
    }

    /// 検索には現在取得済みの表示名のみを使う。プレイヤーIDは検索対象にしない。
    private func playerNames(for session: GameResult) -> [String] {
        session.playerIDs.compactMap { playerByID[$0]?.name }
    }

    /// 表示用の局数
    private func roundCountText(for session: GameResult) -> String {
        guard let id = session.id else { return "0" }
        return "\(roundCounts[id, default: 0])"
    }

    /// 情報表示用のピル
    private func infoPill(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            Text(text)
                .font(.caption2)
                .lineLimit(1)
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemBackground))
        .clipShape(Capsule())
    }

    private var sortedSessions: [GameResult] {
        let terms = LocalListQuery.terms(for: searchText)
        let sessions = currentResults.filter { session in
            guard !terms.isEmpty else { return true }
            let title = session.title.isEmpty ? "タイトルなし" : session.title
            let fields = [title, "登録 \(session.playerIDs.count)人", "対局数 \(roundCountText(for: session))"]
                + playerNames(for: session) + LocalListQuery.dateFields(for: session.date)
            return LocalListQuery.matches(terms: terms, fields: fields)
        }
        return LocalListQuery.ordered(sessions, by: sortOrder, date: { $0.date }) {
            $0.title.isEmpty ? "タイトルなし" : $0.title
        }
    }

    /// プレイヤー一覧の購読を開始する
    private func startPlayersListenerIfNeeded() {
        guard playersListener == nil else { return }
        guard let recordID = record.id, !recordID.isEmpty else { return }

        playersListener = storage.subscribePlayers(for: recordID) { list in
            Task { @MainActor in
                self.allPlayers = list
            }
        }
    }

    /// 対局ごとの局数購読を開始する
    private func startRoundCountListenersIfNeeded() {
        guard let recordID = record.id, !recordID.isEmpty else { return }

        let sessionIDs = Set(currentResults.compactMap { $0.id })

        for id in sessionIDs {
            if roundCountListeners[id] != nil { continue }
            roundCountListeners[id] = storage.subscribeGameRounds(
                for: recordID,
                resultID: id
            ) { list in
                Task { @MainActor in
                    roundCounts[id] = list.count
                }
            }
        }

        for (id, listener) in roundCountListeners where !sessionIDs.contains(id) {
            listener.remove()
            roundCountListeners.removeValue(forKey: id)
            roundCounts.removeValue(forKey: id)
        }
    }


    /// 対局情報を削除する
    @MainActor
    private func deleteSession(_ session: GameResult) async {
        guard canDeleteSessions else {
            sessionDeletionError = "記録の管理者権限をご確認ください。"
            return
        }
        guard !isDeletingSession else { return }
        isDeletingSession = true
        defer { isDeletingSession = false }
        guard let recordID = record.id else { return }
        guard let sessionID = session.id else { return }

        do {
            try await FirestoreStorage().deleteGameResult(recordID: recordID, resultID: sessionID)
        } catch {
            sessionDeletionError = error.localizedDescription
        }
    }
}

#Preview {
    GameSessionListPreview()
}

/// 対局結果一覧のプレビュー
private struct GameSessionListPreview: View {
    init() {
        let vm = StorageViewModel.shared
        vm.gameResults = [
            GameResult(
                id: "session1",
                gameRecordID: "record123",
                date: Date(),
                title: "半荘1回目",
                rate: 50.0,
                basePoints: 25000,
                playerIDs: ["p1", "p2", "p3", "p4"],
                updatedAt: nil
            ),
            GameResult(
                id: "session2",
                gameRecordID: "record123",
                date: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date(),
                title: "半荘2回目",
                rate: 20.0,
                basePoints: 30000,
                playerIDs: ["p1", "p2", "p5"],
                updatedAt: nil
            )
        ]
    }

    var body: some View {
        NavigationStack {
            GameSessionListView(
                record: GameRecord(
                    id: "record123",
                    date: Date(),
                    title: "自宅麻雀",
                    description: "半荘赤ドラあり",
                    createdBy: "user123",
                    memberIDs: ["user123", "user456", "user789"],
                    inviteCode: "ABCD2345",
                    updatedAt: nil
                )
            )
        }
        .environmentObject(SubscriptionEntitlementReader())
    }
}
