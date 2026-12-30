//
//  AppUpdateUIFixture.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Isolated simulator UI fixture; no Firebase/Google Ads/network, never in app target.
import SwiftUI

@main struct AppUpdateUIFixture: App {
    @StateObject private var updates = AppUpdateModel(currentVersion: "2.0.0", fetchPolicy: {
        let testCase = ProcessInfo.processInfo.environment["MAHJONG_UPDATE_QA"] ?? "baseline"
        try await Task.sleep(for:.milliseconds(100))
        if testCase == "timeout" { throw URLError(.timedOut) }
        let (latest,minimum) = switch testCase {
        case "required": ("2.2.0","2.1.0")
        case "optional": ("2.1.0","2.0.0")
        case "invalid": ("2.0.0","2.1.0")
        default: ("2.0.0","2.0.0")
        }
        return try AppUpdatePolicy.decode(Data("{\"schemaVersion\":1,\"latestVersion\":\"\(latest)\",\"minimumSupportedVersion\":\"\(minimum)\"}".utf8))
    })
    @StateObject private var logo = StartupLogoModel()
    @State private var adBusy = true
    var body: some Scene {
        WindowGroup {
            if !logo.minimumTimeElapsed {
                StartupLogoView().task { await logo.waitForMinimumDuration() }
            } else {
                Group {
                    if updates.requiresUpdate && !adBusy {
                        RequiredAppUpdateView(updates:updates)
                            .onAppear { print("UPDATE_QA required displayed after adBusy=\(adBusy)") }
                    } else {
                        VStack(spacing:0) {
                            if case let .recommended(version)=updates.notice, !adBusy {
                                AppUpdateBanner(version:version,dismiss:updates.dismissRecommendation)
                                    .onAppear { print("UPDATE_QA recommended displayed") }
                            }
                            NavigationStack {
                                ContentUnavailableView("通常画面（検証用）", systemImage:"checkmark.circle")
                                    .navigationTitle("雀レート")
                            }
                        }
                        .onAppear { print("UPDATE_QA normal root displayed") }
                    }
                }
                .task { await updates.check() }
                .task {
                    try? await Task.sleep(for:.seconds(2))
                    adBusy=false
                    print("UPDATE_QA simulated ad presentation complete")
                }
            }
        }
    }
}
