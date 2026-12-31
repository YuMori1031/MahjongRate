//
//  AdPlacementPolicyTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main struct AdPlacementPolicyTests {
    static func main() {
        var p = AdPlacementPolicy()
        func test(_ condition: Bool, _ name: String) { precondition(condition, name); print("PASS: \(name)") }
        test(!p.canPresent(.interstitial, at: 10, safe: true, eligible: true), "first navigation no interruption")
        p.beginVisit(at: 10)
        test(!p.finishVisit(at: 12), "quick navigation ignored")
        p.beginVisit(at: 20); p.cancelVisit()
        test(!p.finishVisit(at: 50), "abandoned visit ignored")
        for t in [100.0, 130, 160] { p.beginVisit(at: t); test(p.finishVisit(at: t + 20), "completed browsing visit") }
        test(!p.canPresent(.interstitial, at: 181, safe: false, eligible: true), "modal or input blocks fullscreen")
        test(!p.canPresent(.interstitial, at: 181, safe: true, eligible: false), "paid/unknown/pending blocks fullscreen")
        test(p.start(.interstitial, at: 181, safe: true, eligible: true), "third completed visit qualifies")
        test(!p.start(.appOpen, at: 181, safe: true, eligible: true), "shared fullscreen exclusivity")
        p.finish(at: 200)
        for t in [220.0, 250, 280] { p.beginVisit(at: t); _ = p.finishVisit(at: t + 20) }
        test(!p.canPresent(.appOpen, at: 499, safe: true, eligible: true), "shared cooldown from dismissal")
        test(p.start(.appOpen, at: 500, safe: true, eligible: true), "app open reachable after confirmed eligibility and cooldown")
        p.finish(at: 510)
        for t in [600.0, 630, 660] { p.beginVisit(at: t); _ = p.finishVisit(at: t + 20) }
        test(!p.canPresent(.appOpen, at: 1000, safe: true, eligible: true), "app-open session cap")
        test(p.start(.interstitial, at: 1000, safe: true, eligible: true), "second interstitial")
        p.finish(at: 1010)
        for t in [1020.0, 1050, 1080] { p.beginVisit(at: t); _ = p.finishVisit(at: t + 20) }
        test(p.start(.interstitial, at: 1400, safe: true, eligible: true), "third interstitial")
        p.finish(at: 1410)
        for t in [1420.0, 1450, 1480] { p.beginVisit(at: t); _ = p.finishVisit(at: t + 20) }
        test(!p.canPresent(.interstitial, at: 1800, safe: true, eligible: true), "interstitial session cap")
        test(AdPlacementPolicy.eligibleResume(backgroundAt: 0, activeAt: 1800, now: 1800.5), "long background plus prompt return")
        test(!AdPlacementPolicy.eligibleResume(backgroundAt: 0, activeAt: 1700, now: 1700.5), "short background no app open")
        test(!AdPlacementPolicy.eligibleResume(backgroundAt: 0, activeAt: 1800, now: 1801), "late load never displayed")
        test(!AdPlacementPolicy.validCache(loadedAt: 0, now: 10801, format: .appOpen), "expired app-open cache")
        test(!AdPlacementPolicy.validCache(loadedAt: 10, now: 9, format: .interstitial), "clock anomaly fails closed")
        func revalidated(uid: String? = "A", rev: Int = 8, personalized: Bool = false,
                         time: TimeInterval = 1800.5, eligible: Bool = true, safe: Bool = true) -> Bool {
            AdPlacementPolicy.eligibleResumeCandidate(expectedUID: "A", actualUID: uid,
                expectedRevision: 7, actualRevision: rev, expectedPersonalized: false,
                actualPersonalized: personalized, deadline: 1800.8, now: time, eligible: eligible, safe: safe)
        }
        test(revalidated(), "preload survives only one pause and fresh free result")
        test(!revalidated(uid: "B"), "changed uid rejects resume cache")
        test(!revalidated(rev: 9), "changed consent revision rejects resume cache")
        test(!revalidated(personalized: true), "changed ATT rejects resume cache")
        test(!revalidated(eligible: false), "uncertain or paid result rejects resume cache")
        test(!revalidated(safe: false), "active workflow rejects resume cache")
        test(!revalidated(time: 1801), "verification arriving too late rejects resume cache")
        func native(window: Bool = true, eligible: Bool = true, width: Double = 320,
                    height: Double = 380, mediaWidth: Double = 296, mediaHeight: Double = 160,
                    fits: Bool = true) -> Bool {
            AdPlacementPolicy.canAttachNative(inWindow: window, eligible: eligible, cardWidth: width,
                cardHeight: height, mediaWidth: mediaWidth, mediaHeight: mediaHeight, mediaFitsCard: fits)
        }
        test(native(), "native attaches only with real valid geometry")
        test(!native(window: false), "native detached card no attach")
        test(!native(eligible: false), "native paid/unknown/pending no attach")
        test(!native(width: 0, height: 0, mediaWidth: 0, mediaHeight: 0), "zero frame no registration")
        test(!native(mediaWidth: 119.9), "media width below 120 refused")
        test(!native(mediaHeight: 119.9), "media height below 120 refused")
        test(native(mediaWidth: 120, mediaHeight: 120), "actual 120x120 threshold")
        test(!native(fits: false), "clipped media no attach")
        test(!native(mediaWidth: .infinity), "invalid geometry no attach")
    }
}
