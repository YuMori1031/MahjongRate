//
//  StartupLogoView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI

/// システム起動画面の中間色から、水色と青紫のグラデーションへ自然に移行する。
/// 透過ロゴと128ptの論理サイズは従来どおり。
struct StartupLogoView: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 128.0 / 255, green: 196.0 / 255, blue: 246.0 / 255),
                    Color(red: 132.0 / 255, green: 101.0 / 255, blue: 207.0 / 255)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image("LaunchPeacock")
                .resizable()
                .scaledToFit()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
    }
}
