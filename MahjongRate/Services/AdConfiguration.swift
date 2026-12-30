//
//  AdConfiguration.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 広告設定が欠けていても、本体機能を止めず広告だけを無効にする。
struct AdConfiguration {
    let bannerID: String

    static var current: AdConfiguration? {
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        return validated(
            appID: Bundle.main.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String,
            bannerID: Bundle.main.object(forInfoDictionaryKey: "GADBannerIdentifier") as? String,
            debug: debug
        )
    }

    static func validated(appID: String?, bannerID: String?, debug: Bool) -> AdConfiguration? {
        guard let appID, let bannerID,
              appID.range(of: #"^ca-app-pub-[0-9]{16}~[0-9]{10}$"#, options: .regularExpression) == appID.startIndex..<appID.endIndex,
              bannerID.range(of: #"^ca-app-pub-[0-9]{16}/[0-9]{10}$"#, options: .regularExpression) == bannerID.startIndex..<bannerID.endIndex,
              appID.split(separator: "~").first == bannerID.split(separator: "/").first else { return nil }
        // 開発時に本番広告を表示せず、ReleaseでGoogleのサンプル広告へfallbackしない。
        let publisher = appID.dropFirst("ca-app-pub-".count).prefix(16)
        let isSample = publisher == "3940256099942544"
        guard isSample == debug else { return nil }
        return AdConfiguration(bannerID: bannerID)
    }
}
