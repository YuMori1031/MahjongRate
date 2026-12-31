//
//  AdPresentationCoordinator.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Combine
import Foundation
@preconcurrency import GoogleMobileAds
import UIKit

/// すべての広告で同じ同意・非パーソナライズ設定を利用する。
@MainActor enum AdRequests {
    static func make(personalized: Bool) -> Request {
        let request = Request()
        if !personalized {
            let extras = Extras()
            extras.additionalParameters = ["npa": "1"]
            request.register(extras)
        }
        return request
    }
}

/// 全画面広告は、1つの管理オブジェクトで排他的に扱う。
/// 課金・同意・アカウント変更後のロード結果は破棄する。
@MainActor final class AdPresentationCoordinator: NSObject, ObservableObject, FullScreenContentDelegate, NativeAdLoaderDelegate {
    struct Snapshot: Equatable {
        var uid: String?
        var eligible: Bool
        var consentRevision: Int
        var personalized: Bool
        var safe: Bool
        var prefersNative: Bool
    }
    struct OpenCandidate {
        let ad: AppOpenAd
        let uid: String
        let consentRevision: Int
        let personalized: Bool
        let loadedAt: TimeInterval
    }

    @Published private(set) var nativeAd: NativeAd?
    @Published private(set) var isPresenting = false
    private var snapshot = Snapshot(uid: nil, eligible: false, consentRevision: 0,
                                    personalized: false, safe: false, prefersNative: false)
    private var eligibleNow: () -> Bool = { false }
    private var safeNow: () -> Bool = { false }
    private var generation = UUID()
    private var policy = AdPlacementPolicy()
    private var interstitial: (InterstitialAd, TimeInterval)?
    private var appOpen: (AppOpenAd, TimeInterval)?
    private var nativeLoader: AdLoader?
    private var nativeLoadedAt: TimeInterval?
    private var nativeStarted: TimeInterval = -.infinity
    private var lastBannerRequest: TimeInterval = -.infinity
    private var lastInterstitialLoad: TimeInterval = -.infinity
    private var lastOpenLoad: TimeInterval = -.infinity
    private var fullscreenLoading: Set<String> = []
    private var presentedAd: (any FullScreenPresentingAd)?
    private var resumeCandidate: OpenCandidate?
    private var resumeUntil: TimeInterval = -.infinity
    private var resumeID = UUID()
    private var returnID = UUID()

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Key windowが確実にアクティブで、他のモーダルや画面遷移がない場合だけ。
    static var presenter: UIViewController? {
        guard UIApplication.shared.applicationState == .active,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive })
                .flatMap({ $0.windows }).first(where: { $0.isKeyWindow }),
              let root = window.rootViewController,
              noPresentationOrTransition(root),
              !root.isBeingDismissed, !root.isBeingPresented, window.endEditingCheck == false else { return nil }
        return root
    }

    private static func noPresentationOrTransition(_ vc: UIViewController) -> Bool {
        vc.presentedViewController == nil && vc.transitionCoordinator == nil &&
        !vc.isBeingPresented && !vc.isBeingDismissed &&
        vc.children.allSatisfy(noPresentationOrTransition)
    }

    func update(_ next: Snapshot, eligible: @escaping () -> Bool, safe: @escaping () -> Bool) {
        eligibleNow = eligible
        safeNow = safe
        let old = snapshot
        snapshot = next
        if old.uid != next.uid { cancelResume(); policy.cancelVisit() }
        if old.uid != next.uid || old.eligible != next.eligible ||
            old.consentRevision != next.consentRevision || old.personalized != next.personalized {
            invalidateLoadedAds()
        }
        // 画面切替でネイティブ広告の表示を持ち越さない。
        if !next.safe || !next.prefersNative {
            nativeLoader?.delegate = nil
            nativeLoader = nil
            nativeAd = nil
            nativeLoadedAt = nil
        }
        if !next.safe { returnID = UUID() }
        if next.safe && !old.safe {
            // 先読みのみ。SwiftUIの画面遷移を待つが、遅れて表示はしない。
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.preloadIfSafe()
            }
        }
        preloadIfSafe()
    }

    private var mayRequest: Bool {
        snapshot.eligible && eligibleNow() && snapshot.uid != nil
    }

    private var mayPresent: Bool {
        mayRequest && snapshot.safe && safeNow() && !isPresenting && Self.presenter != nil
    }

    /// Viewの古い値captureではなく、最新の同意・本人・画面・ロード中の実アセットを再検査する。
    func canRenderNative(_ candidate: NativeAd) -> Bool {
        mayPresent && nativeAd === candidate
    }

    /// 同じ広告をいったん登録解除した後は別のカードへ持ち越さない。
    func discardRenderedNative(_ candidate: NativeAd) {
        guard nativeAd === candidate else { return }
        nativeAd = nil
        nativeLoadedAt = nil
    }

    private func invalidateLoadedAds() {
        generation = UUID()
        interstitial = nil
        appOpen = nil
        nativeLoader?.delegate = nil
        nativeLoader = nil
        nativeAd = nil
        nativeLoadedAt = nil
        // 実行中のSDK loadは取り消せない。古い完了は世代で拒否する。
        // ロード間隔は維持し、権限の揺れで連続リクエストしない。
        returnID = UUID()
    }

    func reserveBannerRequest() -> Bool {
        guard mayPresent, Self.now - lastBannerRequest >= 30 else { return false }
        lastBannerRequest = Self.now
        return true
    }

    func beginRecordVisit() {
        policy.beginVisit(at: Self.now)
        cancelResume()
    }

    func finishRecordVisit() {
        guard policy.finishVisit(at: Self.now) else { return }
        let token = UUID()
        returnID = token
        // 戻る遷移が落ち着く瞬間に一度だけ試す。ロード待ちや遅延再試行は行わない。
        let deadline = Self.now + 0.65
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, self.returnID == token, Self.now <= deadline else { return }
            self.presentInterstitial()
            self.preloadIfSafe()
        }
    }

    func cancelRecordVisit() { policy.cancelVisit(); returnID = UUID() }

    /// 背景復帰中にサーバー判定をやり直す。既にロード済みの広告だけ候補にする。
    func beginResume(backgroundAt: TimeInterval?, activeAt: TimeInterval, uid: String?) {
        cancelResume()
        guard !isPresenting, let backgroundAt, let uid, snapshot.uid == uid, snapshot.eligible,
              AdPlacementPolicy.eligibleResume(backgroundAt: backgroundAt, activeAt: activeAt, now: activeAt),
              let cached = appOpen,
              AdPlacementPolicy.validCache(loadedAt: cached.1, now: activeAt, format: .appOpen) else { return }
        appOpen = nil
        let token = resumeID
        resumeCandidate = OpenCandidate(ad: cached.0, uid: uid, consentRevision: snapshot.consentRevision,
                                        personalized: snapshot.personalized, loadedAt: cached.1)
        resumeUntil = activeAt + AdPlacementPolicy.resumeWindow
        // 確認が長引いた場合、候補自体も速やかに破棄する。
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, self.resumeID == token else { return }
            self.cancelResume()
        }
    }

    /// 本人の操作はアプリ復帰を完了したとみなし、遅れて広告を出さない。
    /// 新しい操作が始まれば、復帰広告や戻る遷移の広告を遅れて出さない。
    func cancelPendingFullscreenOnInteraction() {
        returnID = UUID()
        cancelResume()
    }

    func cancelResume() {
        resumeID = UUID()
        resumeCandidate = nil
        resumeUntil = -.infinity
    }

    func finishResume(uid: String?, consentRevision: Int, personalized: Bool) {
        let candidate = resumeCandidate
        let deadline = resumeUntil
        cancelResume()
        guard let candidate,
              AdPlacementPolicy.eligibleResumeCandidate(expectedUID: candidate.uid, actualUID: uid,
                  expectedRevision: candidate.consentRevision, actualRevision: consentRevision,
                  expectedPersonalized: candidate.personalized, actualPersonalized: personalized,
                  deadline: deadline, now: Self.now, eligible: mayRequest, safe: mayPresent),
              let presenter = Self.presenter,
              AdPlacementPolicy.validCache(loadedAt: candidate.loadedAt, now: Self.now, format: .appOpen),
              policy.canPresent(.appOpen, at: Self.now, safe: true, eligible: true),
              (try? candidate.ad.canPresent(from: presenter)) != nil else { return }
        guard policy.start(.appOpen, at: Self.now, safe: mayPresent, eligible: mayRequest) else { return }
        present(candidate.ad, from: presenter)
    }

    private func presentInterstitial() {
        guard mayPresent, let presenter = Self.presenter, let candidate = interstitial,
              AdPlacementPolicy.validCache(loadedAt: candidate.1, now: Self.now, format: .interstitial),
              policy.canPresent(.interstitial, at: Self.now, safe: true, eligible: true),
              (try? candidate.0.canPresent(from: presenter)) != nil else { return }
        guard policy.start(.interstitial, at: Self.now, safe: mayPresent, eligible: mayRequest) else { return }
        interstitial = nil
        cancelResume()
        present(candidate.0, from: presenter)
    }

    private func present(_ ad: any FullScreenPresentingAd, from controller: UIViewController) {
        isPresenting = true
        presentedAd = ad
        nativeAd = nil
        ad.fullScreenContentDelegate = self
        if let open = ad as? AppOpenAd { open.present(from: controller) }
        else if let interstitial = ad as? InterstitialAd { interstitial.present(from: controller) }
    }

    func adDidDismissFullScreenContent(_ ad: any FullScreenPresentingAd) { finish(ad) }
    func ad(_ ad: any FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) { finish(ad) }

    private func finish(_ ad: any FullScreenPresentingAd) {
        guard let presentedAd, presentedAd === ad else { return }
        self.presentedAd = nil
        ad.fullScreenContentDelegate = nil
        policy.finish(at: Self.now)
        isPresenting = false
        // SDKの表示終了によるforeground通知から再表示しない。
        cancelResume()
    }

    private func preloadIfSafe() {
        guard mayPresent, let configuration = AdConfiguration.current,
              let presenter = Self.presenter else { return }
        let now = Self.now
        if let c = interstitial, !AdPlacementPolicy.validCache(loadedAt: c.1, now: now, format: .interstitial) { interstitial = nil }
        if let c = appOpen, !AdPlacementPolicy.validCache(loadedAt: c.1, now: now, format: .appOpen) { appOpen = nil }
        if let loaded = nativeLoadedAt, now - loaded > 45 * 60 { nativeAd = nil; nativeLoadedAt = nil }
        if snapshot.prefersNative, nativeAd == nil, nativeLoader == nil,
           let unit = configuration.nativeID, now - nativeStarted >= 90 {
            nativeStarted = now
            let loader = AdLoader(adUnitID: unit, rootViewController: presenter, adTypes: [.native], options: nil)
            nativeLoader = loader
            loader.delegate = self
            loader.load(AdRequests.make(personalized: snapshot.personalized))
        }
        if interstitial == nil, let id = configuration.interstitialID,
           !fullscreenLoading.contains("interstitial"), now - lastInterstitialLoad >= 90,
           policy.interstitialCount < 3 {
            lastInterstitialLoad = now
            fullscreenLoading.insert("interstitial")
            let token = generation, request = AdRequests.make(personalized: snapshot.personalized)
            Task { [weak self] in
                let loaded = try? await InterstitialAd.load(with: id, request: request)
                guard let self else { return }
                self.fullscreenLoading.remove("interstitial")
                guard self.generation == token, self.mayRequest, let loaded else { return }
                self.interstitial = (loaded, Self.now)
            }
        }
        if appOpen == nil, let id = configuration.appOpenID, !fullscreenLoading.contains("open"),
           now - lastOpenLoad >= 90, policy.appOpenCount < 1 {
            lastOpenLoad = now
            fullscreenLoading.insert("open")
            let token = generation, request = AdRequests.make(personalized: snapshot.personalized)
            Task { [weak self] in
                let loaded = try? await AppOpenAd.load(with: id, request: request)
                guard let self else { return }
                self.fullscreenLoading.remove("open")
                guard self.generation == token, self.mayRequest, let loaded else { return }
                self.appOpen = (loaded, Self.now)
            }
        }
    }

    nonisolated func adLoader(_ adLoader: AdLoader, didReceive nativeAd: NativeAd) {
        DispatchQueue.main.async { [weak self] in
            guard let self, adLoader === self.nativeLoader, self.mayPresent, self.snapshot.prefersNative,
                  nativeAd.headline?.isEmpty == false else { return }
            self.nativeAd = nativeAd
            self.nativeLoadedAt = Self.now
        }
    }

    nonisolated func adLoader(_ adLoader: AdLoader, didFailToReceiveAdWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, adLoader === self.nativeLoader else { return }
            self.nativeLoader = nil
        }
    }
    nonisolated func adLoaderDidFinishLoading(_ adLoader: AdLoader) {
        DispatchQueue.main.async { [weak self] in
            guard let self, adLoader === self.nativeLoader else { return }
            self.nativeLoader = nil
        }
    }
}

private extension UIWindow {
    /// フォームのキーボードが表示される状態は全画面広告の対象外。
    var endEditingCheck: Bool {
        func editing(_ view: UIView) -> Bool {
            if view.isFirstResponder && (view is UITextField || view is UITextView) { return true }
            return view.subviews.contains(where: editing)
        }
        return editing(self)
    }
}
