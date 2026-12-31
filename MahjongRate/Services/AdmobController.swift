//
//  AdmobController.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import GoogleMobileAds
import AppTrackingTransparency
import UserMessagingPlatform
import UIKit

extension AdmobController {
    convenience init() {
        self.init(client: GoogleAdConsentClient())
    }
}

/// Google UMPとATTを利用する本番用の実装。
@MainActor
private final class GoogleAdConsentClient: AdConsentClient {
    private let hasValidConfiguration = AdConfiguration.current != nil
    var canRequestAds: Bool { hasValidConfiguration && ConsentInformation.shared.canRequestAds }
    var privacyOptionsRequired: Bool {
        hasValidConfiguration && ConsentInformation.shared.privacyOptionsRequirementStatus == .required
    }
    var allowsTracking: Bool {
        ATTrackingManager.trackingAuthorizationStatus == .authorized
    }
    var isActive: Bool { hasValidConfiguration && UIApplication.shared.applicationState == .active }

    func updateConsent() async throws {
        let params = RequestParameters()
        #if DEBUG
        // 同意リセット・EEA強制は明示的にテストを行う場合のみ。
        if ProcessInfo.processInfo.arguments.contains("-UMPResetConsent") {
            ConsentInformation.shared.reset()
        }
        if ProcessInfo.processInfo.arguments.contains("-UMPForceEEA") {
            let debug = DebugSettings()
            debug.geography = .EEA
            params.debugSettings = debug
        }
        #endif
        try await ConsentInformation.shared.requestConsentInfoUpdate(with: params)
    }

    func presentRequiredForm() async throws {
        // nilはUMPが最前面のViewControllerを選択する。
        try await ConsentForm.loadAndPresentIfRequired(from: nil)
    }

    func presentPrivacyOptions() async throws {
        try await ConsentForm.presentPrivacyOptionsForm(from: nil)
    }

    func requestTrackingIfNeeded() async {
        guard isActive, ATTrackingManager.trackingAuthorizationStatus == .notDetermined else { return }
        _ = await ATTrackingManager.requestTrackingAuthorization()
    }

    func startAds() async {
        // アプリの年齢レーティングに合わせ、G（全年齢相当）に制限する。
        MobileAds.shared.requestConfiguration.maxAdContentRating = GADMaxAdContentRating.general
        await MobileAds.shared.start()
    }
}
