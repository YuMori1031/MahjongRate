//
//  AdConsentFlowTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@MainActor
final class FakeConsentClient: AdConsentClient {
    var canRequestAds = false
    var privacyOptionsRequired = false
    var allowsTracking = false
    var isActive = true
    var updateFailure = false
    var formFailure = false
    var privacyFailure = false
    var afterForm: Bool?
    var afterPrivacy: Bool?
    var afterTracking: Bool?
    var updates = 0, forms = 0, privacy = 0, tracking = 0, starts = 0
    enum Failure: Error { case simulated }
    func updateConsent() async throws {
        updates += 1
        if updateFailure { throw Failure.simulated }
    }
    func presentRequiredForm() async throws {
        forms += 1
        if formFailure { throw Failure.simulated }
        if let afterForm { canRequestAds = afterForm }
    }
    func presentPrivacyOptions() async throws {
        privacy += 1
        if privacyFailure { throw Failure.simulated }
        if let afterPrivacy { canRequestAds = afterPrivacy }
    }
    func requestTrackingIfNeeded() async {
        tracking += 1
        if let afterTracking { canRequestAds = afterTracking }
    }
    func startAds() async {
        precondition(canRequestAds, "SDK started without consent")
        starts += 1
    }
}

@main
struct AdConsentFlowTests {
    @MainActor
    static func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
        precondition(condition(), label)
        print("PASS: \(label)")
    }

    @MainActor
    static func main() async {
        do {
            let client = FakeConsentClient()
            let controller = AdmobController(client: client)
            controller.setSubscriptionAdvertisingAllowed(true) // verified free account
            await controller.prepare()
            expect(!controller.canShowAds && !controller.canLoadBanner && client.starts == 0 && client.tracking == 0, "同意なしで初期化・広告表示・ATTを行わない")
        }
        do {
            let client = FakeConsentClient()
            client.afterForm = true
            client.privacyOptionsRequired = true
            let controller = AdmobController(client: client)
            controller.setSubscriptionAdvertisingAllowed(true) // verified free account
            await controller.prepare()
            await controller.prepare()
            expect(controller.canLoadBanner && client.starts == 1 && client.updates == 1 && client.forms == 1, "同意後一度だけ起動および広告表示")
            expect(controller.privacyOptionsRequired && !controller.allowPersonalizedAds, "プライバシー入口あり、ATT拒否は非パーソナライズ")
            client.allowsTracking = true
            expect(controller.allowPersonalizedAds, "ATT許可の状態を反映")
            client.afterPrivacy = false
            await controller.showPrivacyOptions()
            expect(!controller.canLoadBanner && client.starts == 1 && client.privacy == 1, "設定で許可失効後は広告停止")
            client.afterPrivacy = true
            await controller.showPrivacyOptions()
            expect(controller.canLoadBanner && client.starts == 1 && controller.bannerRevision == 2, "再同意時にSDK重複起動なし、バナー再作成")
            client.privacyFailure = true
            await controller.showPrivacyOptions()
            expect(controller.canLoadBanner && controller.privacyOptionsError, "設定フォームエラー時は有効な同意を維持してエラー表示")
        }
        for previousConsent in [false, true] {
            let client = FakeConsentClient()
            client.canRequestAds = previousConsent
            client.updateFailure = true
            let controller = AdmobController(client: client)
            controller.setSubscriptionAdvertisingAllowed(true) // verified free account
            await controller.prepare()
            expect(controller.canLoadBanner == previousConsent && client.starts == (previousConsent ? 1 : 0), "同意更新エラー: 前回同意=\(previousConsent)")
        }
        for previousConsent in [false, true] {
            let client = FakeConsentClient()
            client.canRequestAds = previousConsent
            client.formFailure = true
            let controller = AdmobController(client: client)
            controller.setSubscriptionAdvertisingAllowed(true) // verified free account
            await controller.prepare()
            expect(controller.canLoadBanner == previousConsent && client.starts == (previousConsent ? 1 : 0), "フォームエラー: 前回同意=\(previousConsent)")
        }
        do {
            let client = FakeConsentClient()
            client.canRequestAds = true
            client.afterTracking = false
            let controller = AdmobController(client: client)
            controller.setSubscriptionAdvertisingAllowed(true) // verified free account
            await controller.prepare()
            expect(!controller.canLoadBanner && client.starts == 0, "ATT後にも同意を再確認")
        }
        do {
            let client = FakeConsentClient()
            client.isActive = false
            let controller = AdmobController(client: client)
            controller.setSubscriptionAdvertisingAllowed(true) // verified free account
            await controller.prepare()
            expect(client.updates == 0, "非アクティブ時は開始しない")
            client.isActive = true
            client.canRequestAds = true
            await controller.prepare()
            expect(client.updates == 1 && controller.canLoadBanner, "アクティブになった後に開始する")
        }
    }
}
