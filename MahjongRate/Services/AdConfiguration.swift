//
//  AdConfiguration.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 広告設定が欠けても本体は利用可能。追加形式は個別に失敗時無効とする。
struct AdConfiguration {
    let bannerID: String
    let nativeID: String?
    let interstitialID: String?
    let appOpenID: String?

    static var current: AdConfiguration? {
        let app = Bundle.main.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String
        let banner = Bundle.main.object(forInfoDictionaryKey: "GADBannerIdentifier") as? String
        #if DEBUG
        guard validated(appID: app, bannerID: banner, debug: true) != nil else { return nil }
        // Google公式iOS試験専用ユニット（本番ビルドに含めない）。
        return validated(appID: app,
            bannerID: "ca-app-pub-3940256099942544/2435281174",
            nativeID: "ca-app-pub-3940256099942544/3986624511",
            interstitialID: "ca-app-pub-3940256099942544/4411468910",
            appOpenID: "ca-app-pub-3940256099942544/5575463023", debug: true)
        #else
        return validated(appID: app, bannerID: banner,
            nativeID: Bundle.main.object(forInfoDictionaryKey: "GADNativeIdentifier") as? String,
            interstitialID: Bundle.main.object(forInfoDictionaryKey: "GADInterstitialIdentifier") as? String,
            appOpenID: Bundle.main.object(forInfoDictionaryKey: "GADAppOpenIdentifier") as? String,
            debug: false)
        #endif
    }

    static func validated(appID: String?, bannerID: String?, nativeID: String? = nil,
                          interstitialID: String? = nil, appOpenID: String? = nil,
                          debug: Bool) -> AdConfiguration? {
        guard let appID, let bannerID,
              appID.range(of: #"^ca-app-pub-[0-9]{16}~[0-9]{10}$"#, options: .regularExpression) == appID.startIndex..<appID.endIndex,
              bannerID.range(of: #"^ca-app-pub-[0-9]{16}/[0-9]{10}$"#, options: .regularExpression) == bannerID.startIndex..<bannerID.endIndex,
              appID.split(separator: "~").first == bannerID.split(separator: "/").first else { return nil }
        let publisher = appID.dropFirst("ca-app-pub-".count).prefix(16)
        guard (publisher == "3940256099942544") == debug else { return nil }
        let all = [bannerID, nativeID, interstitialID, appOpenID].compactMap { $0 }
        func validOptional(_ unit: String?) -> String? {
            guard let unit,
                  unit.range(of: #"^ca-app-pub-[0-9]{16}/[0-9]{10}$"#, options: .regularExpression) == unit.startIndex..<unit.endIndex,
                  unit.split(separator: "/").first == appID.split(separator: "~").first,
                  all.filter({ $0 == unit }).count == 1 else { return nil }
            return unit
        }
        return AdConfiguration(bannerID: bannerID, nativeID: validOptional(nativeID),
                               interstitialID: validOptional(interstitialID), appOpenID: validOptional(appOpenID))
    }
}
