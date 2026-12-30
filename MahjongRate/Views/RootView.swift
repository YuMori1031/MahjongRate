//
//  RootView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI
import FirebaseAuth

/// アプリのルート画面
struct RootView: View {
    /// 認証状態を監視するViewModel
    @ObservedObject private var auth = AuthViewModel.shared
    /// データストアを注入する環境オブジェクト
    @EnvironmentObject private var storage: StorageViewModel
    /// 広告制御の環境オブジェクト
    @EnvironmentObject private var admob: AdmobController
    @EnvironmentObject private var subscription: SubscriptionEntitlementReader
    @EnvironmentObject private var purchaseService: StoreKitSubscriptionService
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigateToSubscription = false

    /// NavigationStack のパス
    @State private var path: [GameRecord] = []
    /// サイドメニューの表示状態
    @State private var isMenuOpen = false
    /// プロフィール画面への遷移フラグ
    @State private var navigateToProfile = false
    /// アカウント設定画面への遷移フラグ
    @State private var navigateToAccountSettings = false

    /// アプリ全体のルート構成
    var body: some View {
        rootContent
            .task(id: auth.user?.uid) {
                purchaseService.observe(uid: auth.user?.uid, entitlement: subscription)
                await refreshSubscription()
            }
            .onChange(of: scenePhase, handleSceneChange)
            .onChange(of: subscription.state) { _, _ in applySubscriptionAdvertising() }
            .onChange(of: admob.isPreparing, handlePreparingChange)
            .onChange(of: auth.user == nil) { _, isSignedOut in
                if isSignedOut {
                    path.removeAll()
                    navigateToProfile = false
                    navigateToAccountSettings = false
                    navigateToSubscription = false
                    isMenuOpen = false
                }
            }
    }

    private var rootContent: some View {
        let hideAdsForScreenshot = false
        return VStack(spacing: 0) {
            if purchaseService.externalRequest != nil {
                HStack {
                    if auth.user == nil {
                        Text("購入の案内があります。ログインして内容をご確認ください。")
                            .font(.footnote)
                    } else {
                        Button("購入内容を確認") {
                            purchaseService.bindExternalRequest(uid: auth.user?.uid)
                            path.removeAll()
                            navigateToProfile = false
                            navigateToAccountSettings = false
                            isMenuOpen = false
                            navigateToSubscription = true
                        }
                        .disabled(admob.isPreparing || auth.sessionState == .checking || auth.sessionState == .retry)
                    }
                    Spacer()
                    Button("閉じる") { purchaseService.dismissExternalRequest() }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
            }
            if !hideAdsForScreenshot && subscription.state(for: auth.user?.uid).mayShowAds && admob.canLoadBanner && auth.user != nil {
                AdMobBannerView()
                    .id(admob.bannerRevision)
                    .frame(height: 50)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .background(Color(.systemBackground))
            }

            ZStack(alignment: .leading) {
                NavigationStack(path: $path) {
                    Group {
                        if auth.sessionState == .checking {
                            ProgressView("ログイン状態を確認中…")
                        } else if auth.sessionState == .retry {
                            ContentUnavailableView {
                                Label("ログイン状態を確認できません", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text("通信環境を確認して再試行してください。")
                            } actions: {
                                Button("再試行") { auth.retrySession() }
                                Button("ログアウト") { try? auth.signOut() }
                            }
                        } else if auth.user == nil {
                            LoginView()
                        } else {
                            ContentView(
                                path: $path,
                                isMenuOpen: $isMenuOpen,
                                navigateToProfile: $navigateToProfile,
                                navigateToAccountSettings: $navigateToAccountSettings
                            )
                        }
                    }
                    .navigationDestination(for: GameRecord.self) { record in
                        GameRecordDetailView(record: record)
                    }
                    .navigationDestination(isPresented: $navigateToProfile) {
                        ProfileView()
                    }
                    .navigationDestination(isPresented: $navigateToAccountSettings) {
                        AccountSettingsView()
                    }
                    .navigationDestination(isPresented: $navigateToSubscription) {
                        SubscriptionDraftView()
                    }
                }
                .allowsHitTesting(!isMenuOpen)
                if isMenuOpen {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.22)) { isMenuOpen = false } }
                        .zIndex(1)
                        .transition(.opacity)

                    MenuView(
                        isOpen: $isMenuOpen,
                        navigateToProfile: $navigateToProfile,
                        navigateToAccountSettings: $navigateToAccountSettings,
                        navigateToSubscription: $navigateToSubscription
                    )
                    .ignoresSafeArea()
                    .zIndex(2)
                    .transition(.move(edge: .leading))
                }
            }
            // NavigationStack の外側に独立した行として配置する。
            // 下端のフローティングボタンや対局追加ボタンを覆わず、操作領域を確保する。
            if subscription.state(for: auth.user?.uid).mayShowAds && admob.privacyOptionsRequired {
                Button {
                    Task { await admob.showPrivacyOptions() }
                } label: {
                    Label("広告のプライバシー設定", systemImage: "hand.raised")
                        .font(.footnote)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(admob.isPreparing)
                .background(Color(.systemBackground))
            }
        }
        .alert("広告のプライバシー設定", isPresented: Binding(
            get: { admob.privacyOptionsError },
            set: { if !$0 { admob.dismissPrivacyOptionsError() } }
        )) {
            Button("OK", role: .cancel) { admob.dismissPrivacyOptionsError() }
        } message: {
            Text("設定を表示できませんでした。通信環境を確認して再試行してください。")
        }
    }

    private func handleSceneChange(_ old: ScenePhase, _ phase: ScenePhase) {
        if phase == .active { Task { await refreshSubscription() } }
    }

    private func applySubscriptionAdvertising() {
        let allowed = subscription.state(for: auth.user?.uid).mayShowAds
        admob.setSubscriptionAdvertisingAllowed(allowed)
        if allowed { Task { await admob.prepare() } }
    }

    private func handlePreparingChange(_ old: Bool, _ preparing: Bool) {
        if !preparing && subscription.state(for: auth.user?.uid).mayShowAds {
            Task { await admob.prepare() }
        }
    }

    private func refreshSubscription() async {
        admob.setSubscriptionAdvertisingAllowed(false)
        let uid = auth.user?.uid
        await subscription.refresh(uid: uid)
        guard uid == auth.user?.uid, !Task.isCancelled else { return }
        let allowed = subscription.state(for: uid).mayShowAds
        admob.setSubscriptionAdvertisingAllowed(allowed)
        if allowed { await admob.prepare() }
    }
}

#Preview {
    let admobController = AdmobController()

    return RootView()
        .environmentObject(admobController)
        .environmentObject(SubscriptionEntitlementReader())
        .environmentObject(StoreKitSubscriptionService())
}
