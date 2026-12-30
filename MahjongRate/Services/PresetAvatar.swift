//
//  PresetAvatar.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// Stable server allowlist, not arbitrary user-supplied SF Symbol/color strings.
enum PresetAvatar: String, CaseIterable, Identifiable {
    case person = "person.blue", cat = "cat.orange", dog = "dog.green", bird = "bird.purple"
    case moon = "moon.indigo", star = "star.yellow", leaf = "leaf.teal", mountain = "mountain.gray"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .person: "person.fill"
        case .cat: "cat.fill"
        case .dog: "dog.fill"
        case .bird: "bird.fill"
        case .moon: "moon.stars.fill"
        case .star: "star.fill"
        case .leaf: "leaf.fill"
        case .mountain: "mountain.2.fill"
        }
    }

    var label: String {
        switch self {
        case .person: "人物"
        case .cat: "ねこ"
        case .dog: "いぬ"
        case .bird: "とり"
        case .moon: "月"
        case .star: "星"
        case .leaf: "葉"
        case .mountain: "山"
        }
    }
}
