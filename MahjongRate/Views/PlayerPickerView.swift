//
//  PlayerPickerView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/04.
//

import SwiftUI
import FirebaseFirestore
import FirebaseAuth

/// プレイヤー選択と追加を行う画面
struct PlayerPickerView: View {
    /// 対象の記録ID
    let recordID: String
    @EnvironmentObject private var subscription: SubscriptionEntitlementReader
    @ObservedObject private var records = StorageViewModel.shared
    private var ownerUID: String? { records.gameRecords.first { $0.id == recordID }?.createdBy }
    private var canManage: Bool { SubscriptionPermissions.paidOwner(uid: Auth.auth().currentUser?.uid, owner: ownerUID, state: subscription.state(for: Auth.auth().currentUser?.uid)) }
    /// 選択中のプレイヤーID
    @Binding var selectedIDs: [String]

    /// 画面を閉じるための環境値
    @Environment(\.dismiss) private var dismiss

    /// 全プレイヤーの一覧
    @State private var allPlayers: [Player] = []
    /// プレイヤー購読のリスナー
    @State private var listener: ListenerRegistration? = nil

    /// チェック中のプレイヤーID
    @State private var checkedIDs: Set<String> = []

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

    /// Firestore の読み書きを行う窓口
    private let storage = FirestoreStorage()

    /// 追加入力のトリム済み文字列
    private var trimmedNewName: String {
        newPlayerName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 追加できるかどうか
    private var canAddPlayer: Bool {
        canManage && CatalogTransactionStore.validText(trimmedNewName) && !isSavingAdd && !isDeletingPlayer
    }

    /// 選択済みプレイヤーの一覧
    private var checkedPlayers: [Player] {
        allPlayers.filter { p in
            guard let id = p.id else { return false }
            return checkedIDs.contains(id)
        }
    }

    /// プレイヤー選択画面
    var body: some View {
        VStack(spacing: 0) {
            List {
                Section(header: Text("新規プレイヤーを追加")) {
                    if !canManage { SubscriptionPermissionNotice(ownerUID: ownerUID) }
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

                Section(header: Text("登録プレイヤー（タップで選択）")) {
                    if allPlayers.isEmpty {
                        Text("プレイヤーがまだ登録されていません。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(allPlayers) { p in
                            HStack {
                                Text(p.name)
                                if p.isArchived {
                                    Text("過去のプレイヤー").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let id = p.id, checkedIDs.contains(id) {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                toggleCheck(p)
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
                                .disabled(!canManage || p.isArchived || isSavingAdd || isDeletingPlayer)
                            }
                        }
                    }
                }

            }

            Button {
                commitSelectionAndClose()
            } label: {
                Text("保存（\(min(checkedPlayers.count, 10))人を反映）")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .foregroundColor(.white)
                    .background(checkedPlayers.isEmpty ? Color.gray.opacity(0.3) : Color.blue)
                    .cornerRadius(10)
                    .padding()
            }
            .disabled(checkedPlayers.isEmpty || isSavingAdd || isDeletingPlayer)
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
            checkedIDs = Set(selectedIDs)
            startListening()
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
            Task { @MainActor in
                // 古い対局の選択済み参照は表示に残すが、新規選択は許可しない。
                self.allPlayers = list.filter {
                    !$0.isArchived || selectedIDs.contains($0.id ?? "") || checkedIDs.contains($0.id ?? "")
                }
            }
        }
    }

    /// 選択状態を切り替える
    private func toggleCheck(_ p: Player) {
        guard let id = p.id else { return }
        if checkedIDs.contains(id) {
            checkedIDs.remove(id)
        } else if !p.isArchived || selectedIDs.contains(id) {
            checkedIDs.insert(id)
        }
    }

    /// 選択内容を確定して閉じる
    private func commitSelectionAndClose() {
        let ids = checkedPlayers.compactMap { $0.id }
        guard ids.count == checkedIDs.count,
              !checkedPlayers.contains(where: { $0.isArchived && !selectedIDs.contains($0.id ?? "") }) else {
            alertMessage = "削除されたプレイヤーが選択されています。選択を解除してください。"
            showAlert = true
            return
        }
        if ids.count > 10 {
            alertMessage = "選択できるのは最大10人までです。10人以内にしてください。"
            showAlert = true
            return
        }
        selectedIDs = ids
        dismiss()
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

    /// 既存プレイヤーを削除する
    @MainActor
    private func deletePlayer(_ p: Player) async {
        guard canManage, !isSavingAdd, !isDeletingPlayer, let id = p.id, !p.isArchived else { return }
        isDeletingPlayer = true
        defer { isDeletingPlayer = false }
        do {
            try await storage.deletePlayer(in: recordID, playerID: id)
            checkedIDs.remove(id)
        } catch {
            alertMessage = "削除に失敗しました: \(error.localizedDescription)"
            showAlert = true
        }
    }
}

#Preview {
    @Previewable @State var selectedIDs: [String] = ["p1", "p3"]

    return NavigationStack {
        PlayerPickerView(
            recordID: "preview-record",
            selectedIDs: $selectedIDs
        )
    }
    .environmentObject(SubscriptionEntitlementReader())
}
