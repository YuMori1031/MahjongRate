//
//  SubscriptionAdGateTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@MainActor private final class Fixture: AdConsentClient {
    var canRequestAds = true
    var privacyOptionsRequired = true
    var allowsTracking = false
    var isActive = true
    var updateCalls = 0
    var formCalls = 0
    var privacyCalls = 0
    var attCalls = 0
    var sdkCalls = 0
    var waitForUpdate = false
    var updateContinuation: CheckedContinuation<Void, Never>?
    func updateConsent() async throws {
        updateCalls += 1
        if waitForUpdate { await withCheckedContinuation { updateContinuation = $0 } }
    }
    func presentRequiredForm() async throws { formCalls += 1 }
    func presentPrivacyOptions() async throws { privacyCalls += 1 }
    func requestTrackingIfNeeded() async { attCalls += 1 }
    func startAds() async { sdkCalls += 1 }
    func resumeUpdate() { waitForUpdate = false; updateContinuation?.resume(); updateContinuation = nil }
}

@main struct SubscriptionAdGateTests {
    @MainActor static func main() async {
        let c = Fixture(), a = AdmobController(client: c)
        await a.prepare() // initial unknown
        precondition(c.updateCalls == 0 && c.sdkCalls == 0 && !a.canLoadBanner)
        a.setSubscriptionAdvertisingAllowed(false) // paid
        await a.prepare()
        precondition(c.updateCalls == 0 && c.sdkCalls == 0 && !a.canLoadBanner)
        a.setSubscriptionAdvertisingAllowed(true) // confirmed free
        await a.prepare()
        precondition(c.updateCalls == 1 && c.formCalls == 1 && c.attCalls == 1 && c.sdkCalls == 1 && a.canLoadBanner)
        a.setSubscriptionAdvertisingAllowed(false)
        await a.showPrivacyOptions()
        precondition(!a.canLoadBanner && !a.privacyOptionsRequired && c.privacyCalls == 0)
        a.setSubscriptionAdvertisingAllowed(true)
        await a.prepare()
        precondition(a.canLoadBanner && c.sdkCalls == 1 && c.updateCalls == 2)
        let raceClient = Fixture(); raceClient.waitForUpdate = true
        let race = AdmobController(client: raceClient)
        race.setSubscriptionAdvertisingAllowed(true)
        let preparing = Task { await race.prepare() }
        while raceClient.updateContinuation == nil { await Task.yield() }
        race.setSubscriptionAdvertisingAllowed(false)
        raceClient.resumeUpdate()
        await preparing.value
        precondition(raceClient.formCalls == 0 && raceClient.attCalls == 0 && raceClient.sdkCalls == 0 && !race.canLoadBanner)
        let resumeClient = Fixture(), resume = AdmobController(client: resumeClient)
        resume.setAdvertisingIdentity("A")
        resume.setSubscriptionAdvertisingAllowed(true)
        await resume.prepare()
        let prior = resume.bannerRevision
        resume.pauseForForegroundRefresh()
        precondition(!resume.canLoadBanner && resume.bannerRevision == prior + 1)
        resume.setSubscriptionAdvertisingAllowed(true) // confirmed same free UID
        await resume.prepare()
        precondition(resume.canLoadBanner && resumeClient.updateCalls == 1 && resumeClient.sdkCalls == 1)
        resume.setAdvertisingIdentity("B")
        precondition(!resume.canLoadBanner)
        resume.setSubscriptionAdvertisingAllowed(true)
        await resume.prepare()
        precondition(resume.canLoadBanner && resumeClient.updateCalls == 2)
        resume.setSubscriptionAdvertisingAllowed(false)
        precondition(!resume.canLoadBanner)
        print("PASS subscription ad gate + same-free resume, identity and paid cache invalidation")
    }
}
