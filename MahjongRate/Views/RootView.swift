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
    /// 共通メニューの表示状態
    @State private var isMenuOpen = false
    @StateObject private var additionalAds = AdPresentationCoordinator()
    @State private var recordSurfaceSafe = false
    @State private var prefersNative = false
    @State private var backgroundAt: TimeInterval?
    @State private var refreshSerial = UUID()
    @State private var foregroundCheckPending = false

    private var verifiedFree: Bool {
        guard auth.sessionState == .ready, let uid = auth.user?.uid,
              let current = Auth.auth().currentUser, current.uid == uid, current.isEmailVerified,
              auth.user?.isEmailVerified == true, !purchaseService.isBusy,
              purchaseService.externalRequest == nil,
              !subscription.hasUnresolvedPurchase(for: uid) else { return false }
        return subscription.state(for: uid).mayShowAds
    }

    private var safeRecordList: Bool {
        recordSurfaceSafe && path.isEmpty && !isMenuOpen && !navigateToSubscription &&
        !admob.isPreparing && !admob.privacyOptionsError && !purchaseService.isBusy &&
        purchaseService.externalRequest == nil && scenePhase == .active &&
        backgroundAt == nil && !foregroundCheckPending
    }

    private var currentlyEligible: Bool { verifiedFree && admob.canLoadBanner && !foregroundCheckPending }

    private var adSnapshot: AdPresentationCoordinator.Snapshot {
        .init(uid: auth.user?.uid, eligible: verifiedFree && admob.hasValidAdConsent && !foregroundCheckPending,
              consentRevision: admob.bannerRevision, personalized: admob.allowPersonalizedAds,
              safe: safeRecordList, prefersNative: prefersNative)
    }

    private func updateAdPlacements() {
        additionalAds.update(adSnapshot, eligible: { currentlyEligible }, safe: { safeRecordList })
    }
    /// アプリ全体のルート構成
    var body: some View {
        rootContent
            .task(id: auth.user?.uid) {
                purchaseService.observe(uid: auth.user?.uid, entitlement: subscription)
                await refreshSubscription()
            }
            .onChange(of: scenePhase, handleSceneChange)
            .onChange(of: subscription.state) { _, _ in applySubscriptionAdvertising() }
            .onChange(of: purchaseService.isBusy) { _, _ in
                if purchaseService.isBusy { additionalAds.cancelResume() }
                applySubscriptionAdvertising()
            }
            .onChange(of: purchaseService.externalRequest != nil) { _, _ in
                additionalAds.cancelResume()
                applySubscriptionAdvertising()
            }
            .onChange(of: adSnapshot, initial: true) { _, _ in updateAdPlacements() }
            .onChange(of: path.count) { old, new in
                if old == 0 && new > 0 {
                    additionalAds.cancelPendingFullscreenOnInteraction()
                    if verifiedFree { additionalAds.beginRecordVisit() }
                    else { additionalAds.cancelRecordVisit() }
                } else if old > 0 && new == 0 && currentlyEligible {
                    additionalAds.finishRecordVisit()
                } else {
                    additionalAds.cancelRecordVisit()
                }
            }
            .onChange(of: admob.isPreparing, handlePreparingChange)
            .onChange(of: auth.sessionState) { _, state in
                if state != .ready { isMenuOpen = false; additionalAds.cancelResume(); additionalAds.cancelRecordVisit() }
                applySubscriptionAdvertising()
            }
            .onChange(of: auth.user?.uid) { _, uid in
                additionalAds.cancelResume()
                additionalAds.cancelRecordVisit()
                admob.setAdvertisingIdentity(uid)
                applySubscriptionAdvertising()
            }
            .onChange(of: auth.user == nil) { _, isSignedOut in
                if isSignedOut {
                    path.removeAll()
                    navigateToSubscription = false
                    isMenuOpen = false
                }
            }
    }

    private var rootContent: some View {
        VStack(spacing: 0) {
            if purchaseService.externalRequest != nil {
                HStack {
                    if auth.user == nil {
                        Text("購入の案内があります。ログインして内容をご確認ください。")
                            .font(.footnote)
                    } else {
                        Button("購入内容を確認") {
                            purchaseService.bindExternalRequest(uid: auth.user?.uid)
                            path.removeAll()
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
                        ContentView(path: $path, advertisingAllowed: currentlyEligible && safeRecordList && !additionalAds.isPresenting,
                                    onAdvertisingSurfaceChanged: { safe, native in
                            recordSurfaceSafe = safe
                            prefersNative = native
                            if !safe { additionalAds.cancelResume() }
                        }, onAdvertisingInteraction: { additionalAds.cancelPendingFullscreenOnInteraction() })
                            .environmentObject(additionalAds)
                    }
                }
                .navigationDestination(for: GameRecord.self) { record in
                    GameRecordDetailView(record: record)
                }
                .navigationDestination(isPresented: $navigateToSubscription) {
                    SubscriptionDraftView()
                }
            }
            .environment(\.openAppMenu, auth.user != nil && auth.sessionState == .ready ? {
                additionalAds.cancelPendingFullscreenOnInteraction()
                isMenuOpen = true
            } : nil)
            .sheet(isPresented: $isMenuOpen) {
                NavigationStack {
                    MenuView(isOpen: $isMenuOpen)
                }
                // 設定編集中のスワイプによる意図しない閉じ方を防ぐ。
                // メニューの閉じるボタンと通常の戻る操作は引き続き利用できる。
                .interactiveDismissDisabled()
            }
            // NavigationStack の外側に独立した行として配置する。
            // 本体とは別の安全領域で広告設定の操作領域を確保する。
            if verifiedFree && safeRecordList && admob.privacyOptionsRequired && !additionalAds.isPresenting {
                Button {
                    additionalAds.cancelPendingFullscreenOnInteraction()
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
        if phase == .background {
            backgroundAt = AdPresentationCoordinator.now
            additionalAds.cancelResume()
        }
        if phase == .active {
            let activeAt = AdPresentationCoordinator.now
            let wasConfirmedFree = verifiedFree && admob.hasValidAdConsent
            additionalAds.beginResume(backgroundAt: backgroundAt, activeAt: activeAt, uid: auth.user?.uid)
            foregroundCheckPending = true
            if wasConfirmedFree { admob.pauseForForegroundRefresh() }
            else { admob.setSubscriptionAdvertisingAllowed(false) }
            backgroundAt = nil
            Task { await refreshSubscription(foregroundRefresh: wasConfirmedFree) }
        }
    }

    private func applySubscriptionAdvertising() {
        admob.setAdvertisingIdentity(auth.user?.uid)
        admob.setSubscriptionAdvertisingAllowed(verifiedFree)
        if verifiedFree { Task { await admob.prepare() } }
    }

    private func handlePreparingChange(_ old: Bool, _ preparing: Bool) {
        if preparing { additionalAds.cancelResume() }
        if !preparing && verifiedFree { Task { await admob.prepare() } }
    }

    private func refreshSubscription(foregroundRefresh: Bool = false) async {
        let request = UUID()
        refreshSerial = request
        let uid = auth.user?.uid
        admob.setAdvertisingIdentity(uid)
        if foregroundRefresh && verifiedFree {
            admob.pauseForForegroundRefresh()
        } else {
            additionalAds.cancelResume()
            admob.setSubscriptionAdvertisingAllowed(false)
        }
        await subscription.refresh(uid: uid)
        guard refreshSerial == request, uid == auth.user?.uid, !Task.isCancelled else { return }
        admob.setSubscriptionAdvertisingAllowed(verifiedFree)
        if verifiedFree { await admob.prepare() }
        guard refreshSerial == request, uid == auth.user?.uid, !Task.isCancelled else { return }
        foregroundCheckPending = false
        updateAdPlacements()
        if foregroundRefresh && currentlyEligible && safeRecordList {
            additionalAds.finishResume(uid: uid, consentRevision: admob.bannerRevision,
                                       personalized: admob.allowPersonalizedAds)
        } else {
            additionalAds.cancelResume()
        }
    }
}

#Preview {
    let admobController = AdmobController()

    return RootView()
        .environmentObject(admobController)
        .environmentObject(SubscriptionEntitlementReader())
        .environmentObject(StoreKitSubscriptionService())
}
