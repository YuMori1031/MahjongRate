//
//  StartupLogoView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI

/// システムのLaunchScreenと同じ背景色・透過画像・128ptの論理サイズで表示する。
struct StartupLogoView: View {
    var body: some View {
        ZStack {
            Color("LaunchBackground")
            Image("LaunchPeacock")
                .resizable()
                .scaledToFit()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
    }
}
