//
//  AdConfigurationTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main struct AdConfigurationTests {
    static func main() {
        let productionApp = "ca-app-pub-1234567890123456~1234567890"
        let productionBanner = "ca-app-pub-1234567890123456/1234567890"
        let sampleApp = "ca-app-pub-3940256099942544~1458002511"
        let sampleBanner = "ca-app-pub-3940256099942544/2934735716"
        let checks: [(Bool, String)] = [
            (AdConfiguration.validated(appID: productionApp, bannerID: productionBanner, debug: false) != nil, "valid Release configuration"),
            (AdConfiguration.validated(appID: sampleApp, bannerID: sampleBanner, debug: true) != nil, "valid Debug sample configuration"),
            (AdConfiguration.validated(appID: sampleApp, bannerID: sampleBanner, debug: false) == nil, "Release rejects sample"),
            (AdConfiguration.validated(appID: productionApp, bannerID: productionBanner, debug: true) == nil, "Debug rejects production ads"),
            (AdConfiguration.validated(appID: nil, bannerID: productionBanner, debug: false) == nil, "missing app ID disables ads"),
            (AdConfiguration.validated(appID: productionApp, bannerID: nil, debug: false) == nil, "missing banner ID disables ads"),
            (AdConfiguration.validated(appID: productionApp, bannerID: "$(BANNER_ID)", debug: false) == nil, "unexpanded identifier disables ads"),
            (AdConfiguration.validated(appID: productionApp, bannerID: sampleBanner, debug: false) == nil, "mixed publisher disables ads"),
            (AdConfiguration.validated(appID: productionApp + "\n", bannerID: productionBanner, debug: false) == nil, "whitespace in configuration disables ads")
        ]
        for (pass, title) in checks {
            precondition(pass, title)
            print("PASS", title)
        }
    }
}
