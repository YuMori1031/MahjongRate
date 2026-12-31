//
//  AdConsentFlow.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Combine

/// UMP・ATT・広告SDKへのアクセスを分離し、同意フローを独立して検証する。
@MainActor
protocol AdConsentClient {
    var canRequestAds: Bool { get }
    var privacyOptionsRequired: Bool { get }
    var allowsTracking: Bool { get }
    var isActive: Bool { get }
    func updateConsent() async throws
    func presentRequiredForm() async throws
    func presentPrivacyOptions() async throws
    func requestTrackingIfNeeded() async
    func startAds() async
}

/// 同意が得られない状態では広告SDKの初期化も広告リクエストも行わない。
@MainActor
final class AdmobController: ObservableObject {
    @Published private(set) var canShowAds = false
    @Published private(set) var privacyOptionsRequired = false
    @Published private(set) var isPreparing = false
    @Published private(set) var privacyOptionsError = false
    @Published private(set) var bannerRevision = 0

    private let client: any AdConsentClient
    private var eligibleForAds = false
    private var eligibilityRevision = 0
    private var adUID: String?
    private var didPrepare = false
    private var didStartAds = false

    init(client: any AdConsentClient) {
        self.client = client
    }

    /// ATT許可がない場合は非パーソナライズ広告を要求する。
    /// 地域別同意の内容はUMP/Google Mobile Ads SDK側が引き続き適用する。
    var allowPersonalizedAds: Bool { client.allowsTracking }

    /// ビュー更新時にも最新のUMP状態を確認する。
    var hasValidAdConsent: Bool { eligibleForAds && canShowAds && client.canRequestAds && !isPreparing }
    var canLoadBanner: Bool { hasValidAdConsent && client.isActive }

    /// 異なるアカウントでは前の同意リクエスト/バナーをそのまま使わない。
    func setAdvertisingIdentity(_ uid: String?) {
        guard adUID != uid else { return }
        adUID = uid
        didPrepare = false
        setSubscriptionAdvertisingAllowed(false)
    }

    /// 認証済みサーバーが無料と判定したアカウントだけ広告経路に入れる。
    func setSubscriptionAdvertisingAllowed(_ allowed: Bool) {
        guard eligibleForAds != allowed else { return }
        eligibleForAds = allowed
        eligibilityRevision &+= 1
        if allowed && didPrepare {
            canShowAds = client.canRequestAds && client.isActive
            privacyOptionsRequired = client.privacyOptionsRequired
        } else if !allowed {
            canShowAds = false
            privacyOptionsRequired = false
            didPrepare = false
            bannerRevision &+= 1
        }
    }

    /// 同一ユーザーのフォアグラウンド再検証中は、広告を停止する。
    /// UMPはアプリ起動時の同意情報を保持し、再検証の間に新規広告を要求しない。
    func pauseForForegroundRefresh() {
        guard eligibleForAds else { return }
        eligibleForAds = false
        eligibilityRevision &+= 1
        canShowAds = false
        privacyOptionsRequired = false
        bannerRevision &+= 1
    }

    /// 起動時に一度同意情報を更新する。前回の有効な同意は消去しない。
    func prepare() async {
        guard eligibleForAds, !didPrepare, !isPreparing, client.isActive else { return }
        let revision = eligibilityRevision
        isPreparing = true
        defer { isPreparing = false }

        do {
            try await client.updateConsent()
            // フォームはアプリがアクティブなときだけ表示する。
            guard eligibleForAds, eligibilityRevision == revision, client.isActive else { return }
            try await client.presentRequiredForm()
        } catch {
            // 通信・フォームエラーがあっても、UMPが有効と判定する以前の同意のみ使う。
        }

        guard eligibleForAds, eligibilityRevision == revision, client.isActive else { return }
        privacyOptionsRequired = client.privacyOptionsRequired
        await refreshAdAvailability(revision: revision)
        if eligibleForAds && eligibilityRevision == revision { didPrepare = true }
    }

    /// 設定画面から利用者が同意内容を変更する。
    func showPrivacyOptions() async {
        guard eligibleForAds, !isPreparing, privacyOptionsRequired, client.isActive else { return }
        let revision = eligibilityRevision
        isPreparing = true
        canShowAds = false
        privacyOptionsError = false
        defer { isPreparing = false }

        do {
            try await client.presentPrivacyOptions()
        } catch {
            privacyOptionsError = true
        }

        guard eligibleForAds, eligibilityRevision == revision else { return }
        privacyOptionsRequired = client.privacyOptionsRequired
        bannerRevision &+= 1
        await refreshAdAvailability(revision: revision)
    }

    func dismissPrivacyOptionsError() { privacyOptionsError = false }

    private func refreshAdAvailability(revision: Int) async {
        guard eligibleForAds, eligibilityRevision == revision, client.canRequestAds, client.isActive else {
            canShowAds = false
            return
        }
        await client.requestTrackingIfNeeded()
        // ATT待機中などに状態が変わった場合も許可を再確認する。
        guard eligibleForAds, eligibilityRevision == revision, client.canRequestAds, client.isActive else {
            canShowAds = false
            return
        }
        if !didStartAds {
            didStartAds = true
            await client.startAds()
        }
        canShowAds = eligibleForAds && eligibilityRevision == revision && client.canRequestAds && client.isActive
    }
}
