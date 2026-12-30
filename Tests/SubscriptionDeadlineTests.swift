//
//  SubscriptionDeadlineTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main @MainActor struct SubscriptionDeadlineTests {
    static func main() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let paid = SubscriptionAccessState.paid(validUntil: now.addingTimeInterval(60))
        var n = 0
        func check(_ value: Bool, _ label: String) { precondition(value, label); n += 1; print("PASS \(n) \(label)") }
        check(SubscriptionRefreshPolicy.checking(previous: paid, sameUID: true, now: now) == paid, "same UID valid paid preserved")
        check(SubscriptionRefreshPolicy.checking(previous: paid, sameUID: false, now: now) == .unknown, "wrong UID cannot share paid")
        check(SubscriptionRefreshPolicy.checking(previous: paid, sameUID: true, now: now.addingTimeInterval(60)) == .unknown, "expiry drops paid to unknown")
        check(SubscriptionRefreshPolicy.checking(previous: .free, sameUID: true, now: now) == .unknown, "failed free read is unknown")
        check(!SubscriptionRefreshPolicy.resolved(.free, pending: true).mayShowAds, "pending missing entitlement ads off")
        check(SubscriptionRefreshPolicy.resolved(.free, pending: false).mayShowAds, "confirmed free ads allowed")
        check(SubscriptionRefreshPolicy.resolved(paid, pending: true) == paid, "pending does not revoke paid")
        var state = SubscriptionPendingState()
        state.mark("A", purchase: SubscriptionPurchaseIntent(productID: "monthly", startedAt: now))
        check(state.isPending("A") && !state.isPending("B"), "pending UID isolation")
        state.complete("A", definitivePurchase: false)
        check(state.isPending("A"), "empty scan or transient completed read keeps unresolved")
        check(!state.matchesPurchase("A", productID: "monthly", purchaseDate: now.addingTimeInterval(-1)), "old transaction cannot resolve new intent")
        check(!state.matchesPurchase("A", productID: "yearly", purchaseDate: now.addingTimeInterval(1)), "wrong product cannot resolve")
        check(!state.matchesPurchase("B", productID: "monthly", purchaseDate: now.addingTimeInterval(1)), "wrong account cannot resolve")
        let encoded = try JSONEncoder().encode(state.unresolved)
        state = SubscriptionPendingState(unresolved: try JSONDecoder().decode([String: SubscriptionPurchaseIntent].self, from: encoded))
        check(state.isPending("A"), "unresolved survives restart")
        check(state.matchesPurchase("A", productID: "monthly", purchaseDate: now.addingTimeInterval(1)), "matching future receipt can resolve")
        state.complete("A", definitivePurchase: true)
        check(!state.isPending("A"), "definitive purchase or cancellation resolves")
        state.mark("B")
        state.complete("B", definitivePurchase: false)
        check(!state.isPending("B"), "successful transient scan can clear verification")
        state.mark("C")
        state.complete("C", definitivePurchase: false, keepVerifying: true)
        check(state.isPending("C"), "intermediate receipt does not clear whole scan")
        state.complete("C", definitivePurchase: false)
        let start = Date()
        var resumedLate = false
        do {
            _ = try await SubscriptionDeadline.run(seconds: 0.03) {
                // Continuation deliberately ignores cancellation. Late success
                // still happens but cannot replace the already returned timeout.
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { c.resume() }
                }
                resumedLate = true
                return 42
            }
            preconditionFailure("expected timeout")
        } catch is SubscriptionDeadline.Failure {
            check(Date().timeIntervalSince(start) < 0.12, "noncooperative task returns bounded timeout")
        }
        try await Task.sleep(for: .milliseconds(200))
        check(resumedLate, "late completion occurred without double resume")
        let value = try await SubscriptionDeadline.run(seconds: 1) { 7 }
        check(value == 7, "success before deadline")
        let cancelled = Task {
            try await SubscriptionDeadline.run(seconds: 1) {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { c.resume() }
                }
                return 5
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("expected cancellation") }
        catch is CancellationError { check(true, "caller cancellation returns without waiting") }
        try await Task.sleep(for: .milliseconds(220))
        check(SubscriptionRefreshPolicy.shouldRetryExpiry(state: .unknown, knownExpiry: now,
                                                           allowed: true, now: now), "known expired unknown gets one retry")
        check(!SubscriptionRefreshPolicy.shouldRetryExpiry(state: .unknown, knownExpiry: nil,
                                                            allowed: true, now: now), "ordinary unknown never retries")
        check(!SubscriptionRefreshPolicy.shouldRetryExpiry(state: .unknown, knownExpiry: now,
                                                            allowed: false, now: now), "retry cannot recur")
        check(!SubscriptionRefreshPolicy.shouldRetryExpiry(state: .unknown, knownExpiry: now.addingTimeInterval(1),
                                                            allowed: true, now: now), "future expiry never retries")
        check(!SubscriptionRefreshPolicy.shouldRetryExpiry(state: .free, knownExpiry: now,
                                                            allowed: true, now: now), "confirmed free needs no retry")
        check(!SubscriptionRefreshPolicy.shouldRetryExpiry(state: paid, knownExpiry: now,
                                                            allowed: true, now: now), "renewed paid needs no retry")
        let wake = SubscriptionExpiryWake()
        var completed = false
        var nestedCancelled = true
        wake.schedule(after: 0.01) {
            // Simulates refresh cancelling the old timer as its first action.
            wake.cancel()
            nestedCancelled = Task.isCancelled
            completed = (try? await SubscriptionDeadline.run(seconds: 0.5) { true }) == true
        }
        try await Task.sleep(for: .milliseconds(60))
        check(completed && !nestedCancelled, "expiry wake cannot cancel its own server read")
        var staleFired = false
        wake.schedule(after: 0.08) { staleFired = true }
        wake.cancel()
        try await Task.sleep(for: .milliseconds(100))
        check(!staleFired, "UID or generation replacement cancels pending wake")
        var latestFired = false
        wake.schedule(after: 0.08) { staleFired = true }
        wake.schedule(after: 0.01) { latestFired = true }
        try await Task.sleep(for: .milliseconds(100))
        check(latestFired && !staleFired, "only newest timer runs")
        let tokenA = UUID(), tokenB = UUID()
        check(SubscriptionTransactionOwnership.classify(transactionToken: tokenA, currentToken: tokenA) == .current,
              "same token is current")
        check(SubscriptionTransactionOwnership.classify(transactionToken: tokenA, currentToken: tokenB) == .foreign,
              "explicit different token is foreign")
        check(SubscriptionTransactionOwnership.classify(transactionToken: nil, currentToken: tokenB) == .unbound,
              "absent token is ambiguous, never foreign")
        var afterForeignScan = SubscriptionPendingState()
        afterForeignScan.mark("B")
        afterForeignScan.complete("B", definitivePurchase: false)
        check(SubscriptionRefreshPolicy.resolved(.free, pending: afterForeignScan.isPending("B")) == .free,
              "completed foreign-only scan plus definitive server missing restores free ads")
        check(SubscriptionRefreshPolicy.resolved(.unknown, pending: afterForeignScan.isPending("B")) == .unknown,
              "foreign scan cannot turn invalid server response into free")
        afterForeignScan.mark("B", purchase: SubscriptionPurchaseIntent(productID: "yearly", startedAt: now))
        afterForeignScan.complete("B", definitivePurchase: false)
        check(SubscriptionRefreshPolicy.resolved(.free, pending: afterForeignScan.isPending("B")) == .unknown,
              "foreign scan cannot resolve unrelated ambiguous local purchase")
        check(SubscriptionRefreshPolicy.resolved(paid, pending: afterForeignScan.isPending("B")) == paid,
              "foreign scan cannot override genuine own paid entitlement")
        print("TOTAL \(n)")
    }
}
