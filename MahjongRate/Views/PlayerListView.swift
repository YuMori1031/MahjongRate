//
//  PlayerListView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/09.
//

import SwiftUI
import FirebaseFirestore
import FirebaseAuth

/// プレイヤー一覧の追加・削除を行う画面
struct PlayerListView: View {
    /// 対象の記録ID
    let recordID: String
    @ObservedObject private var auth = AuthViewModel.shared
    @ObservedObject private var records = StorageViewModel.shared
    private var currentRecord: GameRecord? { records.gameRecords.first { $0.id == recordID } }
    private var ownerUID: String? { currentRecord?.createdBy }
    private var memberIDs: [String] { currentRecord?.memberIDs ?? [] }
    private var canManage: Bool {
        RecordPermissions.isOwner(verifiedUID: auth.verifiedRecordUID, owner: ownerUID, memberIDs: memberIDs)
    }

    /// 画面を閉じるための環境値
    @Environment(\.dismiss) private var dismiss

    /// 全プレイヤーの一覧
    @State private var allPlayers: [Player] = []
    /// プレイヤー購読のリスナー
    @State private var listener: ListenerRegistration? = nil

    /// 新規プレイヤー名の入力値
    @State private var newPlayerName: String = ""
    /// 追加処理中かどうか
    @State private var isSavingAdd = false
    @State private var isDeletingPlayer = false
    @State private var submissionID = UUID().uuidString

    /// エラー表示の状態
    @State private var showAlert = false
    /// エラーメッセージ
    @State private var alertMessage = ""
    /// 削除対象のプレイヤー
    @State private var pendingDeletePlayer: Player? = nil
    /// 削除確認アラート表示フラグ
    @State private var isShowingDeleteConfirm = false
    @State private var pendingRenamePlayer: Player?
    @State private var revisedPlayerName = ""
    @State private var isShowingRename = false
    @State private var isRenaming = false

    /// Firestore の読み書きを行う窓口
    private let storage = FirestoreStorage()

    /// プレビュー実行中かどうか
    private var isPreview: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    /// 追加入力のトリム済み文字列
    private var trimmedNewName: String {
        newPlayerName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 追加できるかどうか
    private var canAddPlayer: Bool {
        canManage && CatalogTransactionStore.validText(trimmedNewName) && !isSavingAdd && !isDeletingPlayer && !isRenaming && !isPreview
    }

    /// 画面の本体
    var body: some View {
        List {
            Section(header: Text("新規プレイヤーを追加")) {
                if !canManage { RecordPermissionNotice(ownerUID: ownerUID, memberIDs: memberIDs) }
                HStack {
                    TextField("名前", text: $newPlayerName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .disabled(!canManage || isSavingAdd || isDeletingPlayer)

                    Button(isSavingAdd ? "追加中…" : "追加") {
                        Task { await addNewPlayer() }
                    }
                    .disabled(!canAddPlayer)
                }

                if trimmedNewName.unicodeScalars.count > 200 {
                    Text("名前は200文字以内にしてください。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if allPlayers.filter { !$0.isArchived }.count >= 10 {
                    Text("プレイヤーは最大10人まで登録できます。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section(header: Text("登録プレイヤー")) {
                if allPlayers.filter({ !$0.isArchived }).isEmpty {
                    Text("プレイヤーがまだ登録されていません。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(allPlayers.filter { !$0.isArchived }) { p in
                        HStack {
                            Text(p.name)
                            Spacer()
                            Button { beginRename(p) } label: { Image(systemName: "pencil") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("名前を変更")
                                .disabled(!canManage)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                pendingDeletePlayer = p
                                DispatchQueue.main.async {
                                    isShowingDeleteConfirm = true
                                }
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                            .tint(.red)
                            .disabled(!canManage || isPreview || isSavingAdd || isDeletingPlayer)
                        }
                    }
                }
            }
            if allPlayers.contains(where: { $0.isArchived }) {
                Section("過去のプレイヤー") {
                    ForEach(allPlayers.filter { $0.isArchived }) { p in
                        HStack {
                            Text(p.name)
                            Spacer()
                            Button { beginRename(p) } label: { Image(systemName: "pencil") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("名前を変更")
                                .disabled(!canManage)
                        }
                    }
                    Text("名前だけ変更できます。過去の履歴と得点は保持されます。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("プレイヤー")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isSavingAdd || isDeletingPlayer)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("閉じる") { dismiss() }
                    .disabled(isSavingAdd || isDeletingPlayer)
            }
        }
        .task {
            if isPreview {
                allPlayers = PreviewData.players
            } else {
                startListening()
            }
        }
        .onDisappear {
            listener?.remove()
            listener = nil
        }
        .alert("エラー", isPresented: $showAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .alert("名前を変更", isPresented: $isShowingRename) {
            TextField("表示名・匿名名", text: $revisedPlayerName)
            Button("キャンセル", role: .cancel) { pendingRenamePlayer = nil }
            Button("保存") { Task { await renameSelectedPlayer() } }
                .disabled(!CatalogTransactionStore.validText(revisedPlayerName.trimmingCharacters(in: .whitespacesAndNewlines)))
        } message: {
            Text("名前だけを変更し、対局履歴の参照や得点は変更しません。個人情報を削除する場合は匿名名に変更してください。")
        }
        .alert("このプレイヤーを削除しますか？", isPresented: $isShowingDeleteConfirm) {
            Button("キャンセル", role: .cancel) {}
            Button("削除", role: .destructive) {
                if let player = pendingDeletePlayer {
                    Task { await deletePlayer(player) }
                }
            }
        } message: {
            if let player = pendingDeletePlayer {
                Text("「\(player.name)」を一覧から削除します。既存記録の参照情報は保持します。")
            }
        }
    }


    /// プレイヤー一覧の購読を開始する
    private func startListening() {
        guard listener == nil else { return }
        listener = storage.subscribePlayers(for: recordID) { list in
            self.allPlayers = list
        }
    }

    /// 新規プレイヤーを追加する
    @MainActor
    private func addNewPlayer() async {
        guard canAddPlayer else { return }
        let name = trimmedNewName
        isSavingAdd = true
        defer { isSavingAdd = false }

        do {
            _ = try await storage.addPlayer(to: recordID, name: name, submissionID: submissionID)
            newPlayerName = ""
            submissionID = UUID().uuidString
        } catch {
            alertMessage = "追加に失敗しました: \(error.localizedDescription)"
            showAlert = true
        }
    }

    private func beginRename(_ player: Player) {
        guard canManage, !isPreview, !isSavingAdd, !isDeletingPlayer, !isRenaming else { return }
        pendingRenamePlayer = player
        revisedPlayerName = player.name
        isShowingRename = true
    }

    @MainActor private func renameSelectedPlayer() async {
        guard canManage, let id = pendingRenamePlayer?.id, !isRenaming else { return }
        isRenaming = true
        defer { isRenaming = false; pendingRenamePlayer = nil }
        do {
            try await storage.updatePlayer(in: recordID, playerID: id, name: revisedPlayerName)
        } catch {
            alertMessage = "名前の変更に失敗しました: \(error.localizedDescription)"
            showAlert = true
        }
    }

    /// 既存プレイヤーを削除する
    @MainActor
    private func deletePlayer(_ p: Player) async {
        guard canManage, !isPreview else { return }
        guard !isSavingAdd, !isDeletingPlayer, let id = p.id, !p.isArchived else { return }
        isDeletingPlayer = true
        defer { isDeletingPlayer = false }
        do {
            try await storage.deletePlayer(in: recordID, playerID: id)
        } catch {
            alertMessage = "削除に失敗しました: \(error.localizedDescription)"
            showAlert = true
        }
    }
}

#Preview {
    NavigationStack {
        PlayerListView(recordID: "preview-record")
    }
    .environmentObject(SubscriptionEntitlementReader())
}
