//
//  AppMenuButton.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI

private struct OpenAppMenuKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

extension EnvironmentValues {
    var openAppMenu: (@MainActor @Sendable () -> Void)? {
        get { self[OpenAppMenuKey.self] }
        set { self[OpenAppMenuKey.self] = newValue }
    }
}

/// 認証済みの主要画面だけに表示し、入力モーダルでは使用しない。
struct AppMenuButton: View {
    @Environment(\.openAppMenu) private var openMenu

    var body: some View {
        if let openMenu {
            Button(action: openMenu) {
                Image(systemName: "line.3.horizontal")
            }
            .accessibilityLabel("メニュー")
        }
    }
}
