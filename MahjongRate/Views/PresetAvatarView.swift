//
//  PresetAvatarView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI

struct PresetAvatarView: View {
    let avatar: PresetAvatar

    private var tint: Color {
        switch avatar {
        case .person: .blue
        case .cat: .orange
        case .dog: .green
        case .bird: .purple
        case .moon: .indigo
        case .star: .yellow
        case .leaf: .teal
        case .mountain: .gray
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Circle().fill(tint.opacity(0.17))
                Image(systemName: avatar.symbol)
                    .font(.system(size: min(proxy.size.width, proxy.size.height) * 0.48, weight: .semibold))
                    .foregroundStyle(tint)
            }
        }
        .accessibilityLabel(avatar.label)
    }
}
