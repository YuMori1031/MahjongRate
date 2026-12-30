//
//  MahjongRateApp.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI
import FirebaseCore

/// アプリのエントリポイント
@main
struct MahjongRateApp: App {
    /// 認証状態の監視を行うViewModel
    @ObservedObject private var auth = AuthViewModel.shared
    /// データストアを管理するViewModel
    @StateObject private var storage = StorageViewModel.shared
    /// 広告制御を担当するコントローラ
    @StateObject private var admob = AdmobController()
    /// 初回のロゴ表示を認証・広告初期化とは独立して管理する
    @StateObject private var startupLogo = StartupLogoModel()
    /// サイトの更新方針は認証とは独立して確認する。
    @StateObject private var updates = AppUpdateModel()
    @StateObject private var subscription = SubscriptionEntitlementReader()
    @StateObject private var purchaseService = StoreKitSubscriptionService()
    @Environment(\.scenePhase) private var scenePhase

    /// Firebase設定と初期化を行う
    init() {
        #if DEBUG
        let plistName = "GoogleService-Info-Test"
        print("🏷 [ENV] Running in DEV (Debug) configuration")
        #else
        let plistName = "GoogleService-Info-Prod"
        print("🏷 [ENV] Running in PROD (Release) configuration")
        #endif

        if let filePath = Bundle.main.path(forResource: plistName, ofType: "plist"),
           let options = FirebaseOptions(contentsOfFile: filePath) {
            FirebaseApp.configure(options: options)
        } else {
            fatalError("⚠️ [ENV] \(plistName).plist not found in bundle")
        }

        AuthViewModel.shared.start()

        if let plistPath = Bundle.main.path(forResource: plistName, ofType: "plist") {
            print("📦 [ENV] Loaded plist at path:", plistPath)
        } else {
            print("⚠️ [ENV] \(plistName).plist not found in bundle")
        }

        let pid = FirebaseApp.app()?.options.projectID ?? "nil"
        print("🔑 [ENV] Firebase Project ID:", pid)
    }

    /// アプリのルートシーン
    var body: some Scene {
        WindowGroup {
            Group {
                if !startupLogo.minimumTimeElapsed {
                    StartupLogoView()
                        .task(id: scenePhase) {
                            guard scenePhase == .active else { return }
                            await startupLogo.waitForMinimumDuration()
                        }
                } else {
                    // 認証の復元はinitから継続。ロゴ表示後は通常の確認/ログイン画面へ移る。
                    Group {
                        // UMPまたはATT提示中に通常画面を取り除かない。
                        if updates.requiresUpdate && !admob.isPreparing {
                            RequiredAppUpdateView(updates: updates)
                        } else {
                            VStack(spacing: 0) {
                                if case let .recommended(version) = updates.notice, !admob.isPreparing {
                                    AppUpdateBanner(version: version, dismiss: updates.dismissRecommendation)
                                }
                                RootView()
                                    .environmentObject(storage)
                                    .environmentObject(admob)
                                    .environmentObject(subscription)
                                    .environmentObject(purchaseService)
                            }
                        }
                    }
                    .task { await updates.check() }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { Task { await updates.check() } }
                    }
                }
            }
            .task { purchaseService.observePurchaseIntents() }
        }
    }
}
