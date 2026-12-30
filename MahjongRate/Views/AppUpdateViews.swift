//
//  AppUpdateViews.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI

/// 任意更新は既存の入力・アラートを遮らない小さな案内として表示する。
struct AppUpdateBanner: View {
    let version: AppVersion
    let dismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("アップデートがあります").font(.footnote.weight(.semibold))
                Text("最新版 \(version.description)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("更新") { openURL(AppUpdatePolicy.appStoreURL) }
                .buttonStyle(.bordered)
            Button(action: dismiss) {
                Image(systemName: "xmark").padding(8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更新案内を閉じる")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }
}

/// 必須更新はアプリ内では実行できないので、App Storeと再確認へ案内する。
struct RequiredAppUpdateView: View {
    @ObservedObject var updates: AppUpdateModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        ContentUnavailableView {
            Label("アップデートが必要です", systemImage: "arrow.down.app")
        } description: {
            if case let .required(latest, minimum) = updates.notice {
                Text("雀レートを引き続き利用するには、バージョン\(minimum.description)以上への更新が必要です。最新版は\(latest.description)です。")
            }
        } actions: {
            Button("App Storeを開く") { openURL(AppUpdatePolicy.appStoreURL) }
                .buttonStyle(.borderedProminent)
            Button {
                Task { await updates.check(manual: true) }
            } label: {
                if updates.isChecking { ProgressView() } else { Text("再確認") }
            }
            .disabled(updates.isChecking)
        }
    }
}
