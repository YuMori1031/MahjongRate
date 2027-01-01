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
                NavigationLink {
                    AdvertisingInformationView()
                } label: {
                    Label("広告について", systemImage: "info.circle")
                }
                Link(destination: ContentSafety.supportURL) {
                    Label("お問い合わせ・通報（広告を含む）", systemImage: "flag")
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

/// 広告の選択に使われる情報を、外部サイトに移動せず確認できる画面。
/// 実際の個別広告の選択理由は、SDKから提供される広告内の情報を案内する。
private struct AdvertisingInformationView: View {
    @EnvironmentObject private var admob: AdmobController

    var body: some View {
        List {
            Section("広告の選択に使われる情報") {
                Text("雀レートではGoogle AdMobが広告を配信します。広告の選択には、アプリの内容やIPアドレスから推定されるおおよその地域などが使われる場合があります。")
                Text("トラッキングを許可し、適用される同意条件を満たす場合は、広告識別子や過去のウェブサイト・アプリの利用履歴、興味・関心などが広告の選択に使われる場合があります。")
                Text("広告の表示・操作履歴、端末識別子、アプリの起動や動作状況、診断情報などは、広告の配信・計測・不正防止にも使われる場合があります。雀レートの記録名、参加者名、対局結果、招待コードを広告リクエストに指定することはありません。")
            }
            Section("この端末の設定") {
                if admob.allowPersonalizedAds {
                    Text("トラッキング：許可あり。広告の個別最適化には、適用されるその他の同意条件も使用されます。")
                } else {
                    Text("トラッキング：許可なし。雀レートは非パーソナライズ広告を要求します。")
                }
                Text("トラッキングの許可はiOSの設定で変更できます。同意設定が必要な地域では、記録画面に広告のプライバシー設定が表示されます。")
                Text("個別の広告では、広告内に表示される情報アイコンやAdChoicesから選択理由や設定を確認できる場合があります。")
            }
            Section("不適切な広告") {
                Text("広告の内容と表示日時を、メニューの「お問い合わせ・通報（広告を含む）」からお知らせください。")
            }
        }
        .navigationTitle("広告について")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        MenuView(isOpen: .constant(true))
    }
    .environmentObject(AdmobController())
}
