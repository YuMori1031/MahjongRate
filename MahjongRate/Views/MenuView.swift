//
//  MenuView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI
import FirebaseAuth

/// 共通メニュー画面
struct MenuView: View {
    /// メニューの開閉状態
    @Binding var isOpen: Bool
    /// 認証処理を担当するViewModel
    @ObservedObject private var auth = AuthViewModel.shared
    /// ログアウト確認の表示状態
    @State private var showingLogoutAlert = false
    @AppStorage(LocalMemberBlockList.storageKey) private var blockData = Data()
    @State private var confirmUnblockAll = false

    /// エラーアラートの表示状態
    @State private var isShowingErrorAlert = false
    /// エラーメッセージ
    @State private var errorMessage: String? = nil

    @Environment(\.openURL) private var openURL

    /// プライバシーポリシーのURL
    private let privacyPolicyURL = URL(string: "https://www.yumori.dev/privacy/mahjongrate/v3/")

    /// 現在の画面を保ったまま、標準のメニューシートで設定を開く。
    var body: some View {
        List {
            Section {
                NavigationLink {
                    ProfileView()
                } label: {
                    Label("プロフィール", systemImage: "person.circle")
                }
                NavigationLink {
                    AccountSettingsView()
                } label: {
                    Label("アカウント設定", systemImage: "gearshape")
                }
            }
            Section {
                NavigationLink {
                    SubscriptionDraftView()
                } label: {
                    Label("プレミアム（広告非表示）", systemImage: "crown")
                }
            }
            Section {
                NavigationLink {
                    TermsView()
                } label: {
                    Label("利用規約", systemImage: "doc.text")
                }
                Button {
                    if let url = privacyPolicyURL {
                        openURL(url)
                    }
                } label: {
                    HStack {
                        Image(systemName: "hand.raised")
                        Text("プライバシーポリシー")
                    }
                }
            }

            Section {
                Link(destination: ContentSafety.supportURL) {
                    Label("お問い合わせ・不適切な内容の通報", systemImage: "flag")
                }
                let count = LocalMemberBlockList.members(in: blockData, owner: auth.user?.uid).count
                if count > 0 {
                    Button("ブロックをすべて解除（\(count)件）") {
                        confirmUnblockAll = true
                    }
                }
                Text("通報はサポートフォームで雀レートを選び、対象の記録名・表示名・問題の内容を記入してください。不適切な広告も通報できます。広告の表示内容と表示日時を記入してください。パスワードや招待コードは送らないでください。自動送信は行いません。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("ブロックはこの端末のプロフィール表示に適用されます。共有対局の得点や記録は変更されません。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button {
                    showingLogoutAlert = true
                } label: {
                    HStack {
                        Image(systemName: "arrow.backward.circle")
                        Text("ログアウト")
                    }
                    .foregroundColor(.red)
                }
            }
        }
        .navigationTitle("メニュー")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("閉じる") { isOpen = false }
            }
        }
        .alert("この端末のブロックをすべて解除しますか？", isPresented: $confirmUnblockAll) {
            Button("解除") {
                blockData = LocalMemberBlockList.clear(owner: auth.user?.uid, in: blockData)
            }
            Button("キャンセル", role: .cancel) { }
        }
        .alert("ログアウトしますか？", isPresented: $showingLogoutAlert) {
            Button("ログアウト", role: .destructive) {
                do {
                    try auth.signOut()

                    withAnimation(.easeInOut(duration: 0.3)) {
                        isOpen = false
                    }
                } catch {
                    errorMessage = AuthErrorMapper.message(for: error)
                    isShowingErrorAlert = true
                }
            }
            Button("キャンセル", role: .cancel) { }
        } message: {
            Text("現在のアカウントからログアウトします。")
        }
        .alert("エラー", isPresented: $isShowingErrorAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "エラーが発生しました。")
        }
    }
}

#Preview {
    NavigationStack {
        MenuView(isOpen: .constant(true))
    }
}
