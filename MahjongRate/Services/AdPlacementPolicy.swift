//
//  AdPlacementPolicy.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 全画面広告を表示する条件を、SDKから分離して単調時計で管理する。
struct AdPlacementPolicy {
    enum Format { case interstitial, appOpen }
    static let cooldown: TimeInterval = 300
    static let minVisit: TimeInterval = 15
    static let minBackground: TimeInterval = 30 * 60
    static let resumeWindow: TimeInterval = 0.8
    static let interstitialLifetime: TimeInterval = 45 * 60
    static let appOpenLifetime: TimeInterval = 3 * 60 * 60
    private(set) var visits = 0
    private(set) var interstitialCount = 0
    private(set) var appOpenCount = 0
    private(set) var isPresenting = false
    private var lastFullScreen: TimeInterval?
    private var visitStarted: TimeInterval?

    mutating func beginVisit(at now: TimeInterval) { visitStarted = now }
    mutating func cancelVisit() { visitStarted = nil }
    mutating func finishVisit(at now: TimeInterval) -> Bool {
        defer { visitStarted = nil }
        guard let start = visitStarted, now - start >= Self.minVisit else { return false }
        visits = min(visits + 1, 100)
        return true
    }
    func canPresent(_ format: Format, at now: TimeInterval, safe: Bool, eligible: Bool) -> Bool {
        guard safe, eligible, !isPresenting, visits >= 3,
              lastFullScreen.map({ now - $0 >= Self.cooldown }) ?? true else { return false }
        switch format {
        case .interstitial: return interstitialCount < 3
        case .appOpen: return appOpenCount < 1
        }
    }
    mutating func start(_ format: Format, at now: TimeInterval, safe: Bool, eligible: Bool) -> Bool {
        guard canPresent(format, at: now, safe: safe, eligible: eligible) else { return false }
        isPresenting = true
        lastFullScreen = now
        visits = 0
        switch format {
        case .interstitial: interstitialCount += 1
        case .appOpen: appOpenCount += 1
        }
        return true
    }
    /// 閉じる・失敗どちらの場合も直後の連続広告を避ける。
    mutating func finish(at now: TimeInterval) {
        guard isPresenting else { return }
        isPresenting = false
        lastFullScreen = now
    }
    static func validCache(loadedAt: TimeInterval, now: TimeInterval, format: Format) -> Bool {
        let age = now - loadedAt
        return age >= 0 && age < (format == .interstitial ? interstitialLifetime : appOpenLifetime)
    }
    /// SDKへの登録前に、実メディア領域（動画広告120×120pt以上）と本体の配置を検査する。
    static func canAttachNative(inWindow: Bool, eligible: Bool, cardWidth: Double, cardHeight: Double,
                                mediaWidth: Double, mediaHeight: Double, mediaFitsCard: Bool) -> Bool {
        inWindow && eligible && mediaFitsCard &&
        [cardWidth, cardHeight, mediaWidth, mediaHeight].allSatisfy { $0.isFinite } &&
        cardWidth >= 120 && cardHeight >= 120 && mediaWidth >= 120 && mediaHeight >= 120
    }

    /// 候補を保持しただけでは表示しない。再確認後の資格・同意・本人・時刻を検査する。
    static func eligibleResumeCandidate(expectedUID: String, actualUID: String?,
                                        expectedRevision: Int, actualRevision: Int,
                                        expectedPersonalized: Bool, actualPersonalized: Bool,
                                        deadline: TimeInterval, now: TimeInterval,
                                        eligible: Bool, safe: Bool) -> Bool {
        eligible && safe && actualUID == expectedUID && expectedRevision < Int.max &&
        actualRevision == expectedRevision + 1 && expectedPersonalized == actualPersonalized &&
        now <= deadline && now >= deadline - resumeWindow
    }
    static func eligibleResume(backgroundAt: TimeInterval, activeAt: TimeInterval, now: TimeInterval) -> Bool {
        activeAt - backgroundAt >= minBackground && now >= activeAt && now - activeAt <= resumeWindow
    }
}
