//
//  MemberProfilesStatusRow.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI

/// Actual list row used by the member management sheet, also usable in isolated UI QA.
struct MemberProfilesStatusRow: View {
    let presentation: MemberProfilesLoadState.Presentation
    let retry: () -> Void

    var body: some View {
        switch presentation {
        case .loading:
            ProgressView("参加メンバーを読み込み中…")
                .accessibilityIdentifier("memberProfiles.loading")
        case .failed, .rows:
            VStack(alignment: .leading, spacing: 8) {
                Label("参加メンバーの情報を取得できません", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Text("通信状況を確認して再試行してください。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("再試行", action: retry)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("memberProfiles.retry")
            }
        case .empty:
            Text("参加中のメンバーがいません。")
                .font(.caption)
                .foregroundColor(.secondary)
                .accessibilityIdentifier("memberProfiles.empty")
        }
    }
}
