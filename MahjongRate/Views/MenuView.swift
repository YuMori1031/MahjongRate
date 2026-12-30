//
//  MenuView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI
import FirebaseAuth

/// サイドメニュー画面
struct MenuView: View {
    /// メニューの開閉状態
    @Binding var isOpen: Bool
    /// プロフィール画面への遷移フラグ
    @Binding var navigateToProfile: Bool
    /// アカウント設定画面への遷移フラグ
    @Binding var navigateToAccountSettings: Bool
    @Binding var navigateToSubscription: Bool

    /// 認証処理を担当するViewModel
    @ObservedObject private var auth = AuthViewModel.shared
    /// ログアウト確認の表示状態
    @State private var showingLogoutAlert = false
    /// 利用規約の表示状態
    @State private var showingTerms = false
    @AppStorage(LocalMemberBlockList.storageKey) private var blockData = Data()
    @State private var confirmUnblockAll = false

    /// エラーアラートの表示状態
    @State private var isShowingErrorAlert = false
    /// エラーメッセージ
    @State private var errorMessage: String? = nil

    @Environment(\.openURL) private var openURL

    /// プライバシーポリシーのURL
    private let privacyPolicyURL = URL(string: "https://www.yumori.dev/privacy/mahjongrate/v2/")

    /// 画面幅に合わせたメニュー最大幅
    private let maxWidth = UIScreen.main.bounds.width

    /// サイドメニューの表示
    var body: some View {
        ZStack {
            Color.black
                .edgesIgnoringSafeArea(.all)
                .opacity(isOpen ? 0.7 : 0)
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        isOpen.toggle()
                    }
                }

            ZStack {
                List {
                    Section {
                        Button {
                            withAnimation(.easeInOut(duration: 0.3)) {
                                isOpen.toggle()
                            }
                            navigateToProfile = true
                        } label: {
                            HStack {
                                Image(systemName: "person.circle")
                                Text("プロフィール")
                            }
                        }

                        Button {
                            withAnimation(.easeInOut(duration: 0.3)) {
                                isOpen.toggle()
                            }
                            navigateToAccountSettings = true
                        } label: {
                            HStack {
                                Image(systemName: "gearshape")
                                Text("アカウント設定")
                            }
                        }
                    }

                    Section {
                        Button {
                            withAnimation(.easeInOut(duration: 0.3)) { isOpen = false }
                            navigateToSubscription = true
                        } label: {
                            Label("管理者プラン", systemImage: "crown")
                        }
                    }

                    Section {
                        Button {
                            showingTerms = true
                        } label: {
                            HStack {
                                Image(systemName: "doc.text")
                                Text("利用規約")
                            }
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
                        Text("通報はサポートフォームから対象の記録名・表示名・問題の内容を指定してください。自動送信は行いません。")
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
            }
        }
        .padding(.trailing, maxWidth / 4)
        .offset(x: isOpen ? 0 : -maxWidth)
        .sheet(isPresented: $showingTerms) {
            NavigationStack {
                TermsView()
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
    MenuView(
        isOpen: .constant(true),
        navigateToProfile: .constant(false),
        navigateToAccountSettings: .constant(false),
        navigateToSubscription: .constant(false)
    )
}
