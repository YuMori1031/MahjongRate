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
        // A direct, positively verified foreign result is terminal only for the exact
        // explicit purchase attempt. The scan behavior above stays deliberately fail closed.
        let original = SubscriptionPurchaseIntent(productID: "monthly", startedAt: now)
        let later = SubscriptionPurchaseIntent(productID: "monthly", startedAt: now.addingTimeInterval(1))
        var direct = SubscriptionPendingState()
        direct.mark("A", purchase: original)
        direct.mark("B", purchase: original)
        check(!direct.completeDirectForeignPurchase("A", expected: later, verifiedSupportedProduct: true, ownership: .foreign), "different saved intent cannot resolve")
        check(!direct.completeDirectForeignPurchase("C", expected: original, verifiedSupportedProduct: true, ownership: .foreign), "different UID cannot resolve")
        check(!direct.completeDirectForeignPurchase("A", expected: original, verifiedSupportedProduct: false, ownership: .foreign), "unverified or unsupported product cannot resolve")
        check(!direct.completeDirectForeignPurchase("A", expected: original, verifiedSupportedProduct: true, ownership: .unbound), "nil token cannot resolve")
        check(!direct.completeDirectForeignPurchase("A", expected: original, verifiedSupportedProduct: true, ownership: .current), "own result must be server verified, not locally resolved")
        check(direct.completeDirectForeignPurchase("A", expected: original, verifiedSupportedProduct: true, ownership: .foreign), "direct explicit foreign result resolves exact intent")
        check(!direct.isPending("A") && direct.isPending("B"), "foreign completion isolates UID")
        check(SubscriptionRefreshPolicy.resolved(.free, pending: direct.isPending("A")) == .free, "new verified server free response restores free after direct rejection")
        check(SubscriptionRefreshPolicy.resolved(.unknown, pending: direct.isPending("A")) == .unknown, "foreign result never grants free on missing server verification")
        check(SubscriptionRefreshPolicy.resolved(paid, pending: direct.isPending("A")) == paid, "direct rejection cannot revoke genuine paid state")
        var concurrent = SubscriptionPendingState()
        concurrent.mark("A", purchase: original)
        check(concurrent.completeDirectForeignPurchase("A", expected: original, verifiedSupportedProduct: true, ownership: .foreign, keepVerifying: true), "direct rejection resolves persistent intent while scan continues")
        check(concurrent.unresolved["A"] == nil && concurrent.isPending("A"), "in-flight verification keeps ads suppressed")
        concurrent.complete("A", definitivePurchase: false)
        check(!concurrent.isPending("A"), "finished scan clears transient verification")

        // Legacy v1 intent JSON has no approval field. Decode without erasing it.
        struct OldIntent: Codable { let productID: String; let startedAt: Date }
        let oldEncoded = try JSONEncoder().encode(["A": OldIntent(productID: "monthly", startedAt: now)])
        var retry = SubscriptionPendingState(unresolved: try JSONDecoder().decode([String: SubscriptionPurchaseIntent].self, from: oldEncoded))
        check(retry.retryablePurchase("A", productID: "monthly") == original, "legacy unresolved intent can be explicitly retried for same product")
        check(retry.retryablePurchase("A", productID: "yearly") == nil && retry.retryablePurchase("B", productID: "monthly") == nil, "retry rejects wrong product or UID")
        retry.complete("A", definitivePurchase: false)
        check(retry.unresolved["A"] == original, "retry cancellation preserves original intent")
        check(retry.noteAwaitingApproval("A", expected: original), "direct pending marks approval wait")
        let pendingApproval = retry.unresolved["A"]!
        check(pendingApproval.startedAt == now && pendingApproval.productID == "monthly" && pendingApproval.awaitingApproval == true, "approval wait preserves original intent identity")
        check(retry.retryablePurchase("A", productID: "monthly") == nil, "known approval pending cannot retry Apple purchase")
        check(!retry.completeDirectForeignPurchase("A", expected: pendingApproval, verifiedSupportedProduct: true, ownership: .foreign), "known approval waiting cannot be cleared with foreign receipt")
        let approvalEncoded = try JSONEncoder().encode(retry.unresolved)
        retry = SubscriptionPendingState(unresolved: try JSONDecoder().decode([String: SubscriptionPurchaseIntent].self, from: approvalEncoded))
        check(retry.retryablePurchase("A", productID: "monthly") == nil && retry.isPending("A"), "approval wait survives app restart")
        check(!retry.matchesPurchase("A", productID: "yearly", purchaseDate: now.addingTimeInterval(1)) &&
              !retry.matchesPurchase("A", productID: "monthly", purchaseDate: now.addingTimeInterval(-1)), "latest different product or older receipt cannot resolve original")
        check(retry.matchesPurchase("A", productID: "monthly", purchaseDate: now.addingTimeInterval(1)), "latest matching own receipt can go through server verification")
        retry.complete("A", definitivePurchase: true)
        check(!retry.isPending("A"), "server-verified matching own receipt clears approval pending")
        print("TOTAL \(n)")
    }
}
