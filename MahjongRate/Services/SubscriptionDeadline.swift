//
//  SubscriptionDeadline.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// A bounded wait also returns when the operation ignores cancellation.
/// The losing task cannot resume the continuation twice. Callers must guard
/// UID/generation and cancellation before any side effects after an await.
@MainActor
enum SubscriptionDeadline {
    enum Failure: LocalizedError {
        case timedOut
        var errorDescription: String? {
            "契約確認が時間内に完了しませんでした。後で再確認してください。"
        }
    }

    @MainActor private final class Race<T: Sendable> {
        var continuation: CheckedContinuation<T, Error>?
        var result: Result<T, Error>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?

        func finish(_ value: Result<T, Error>) {
            guard result == nil else { return }
            result = value
            continuation?.resume(with: value)
            continuation = nil
            work?.cancel()
            timer?.cancel()
            work = nil
            timer = nil
        }

        func start(_ c: CheckedContinuation<T, Error>, seconds: Double,
                   operation: @escaping @MainActor @Sendable () async throws -> T) {
            if let result { c.resume(with: result); return }
            continuation = c
            work = Task { @MainActor in
                do { self.finish(.success(try await operation())) }
                catch { self.finish(.failure(error)) }
            }
            timer = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(seconds)) }
                catch { return }
                self.finish(.failure(Failure.timedOut))
            }
        }
    }

    static func run<T: Sendable>(seconds: Double,
                                operation: @escaping @MainActor @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let race = Race<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.start(continuation, seconds: seconds, operation: operation)
            }
        } onCancel: {
            Task { @MainActor in race.finish(.failure(CancellationError())) }
        }
    }
}

/// The scheduled task must detach its handle before running its action:
/// the action itself can refresh and cancel/reschedule this wake without
/// cancelling the currently executing server read.
@MainActor
final class SubscriptionExpiryWake {
    private var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
    }

    func schedule(after delay: TimeInterval, action: @escaping @MainActor () async -> Void) {
        cancel()
        task = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(delay, 0))) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            await action()
        }
    }
}

/// Pure policy: server read failures never grant free or paid state. A paid
/// snapshot already verified for the same UID is kept only until its expiry.
enum SubscriptionRefreshPolicy {
    static func checking(previous: SubscriptionAccessState, sameUID: Bool,
                         now: Date = Date()) -> SubscriptionAccessState {
        sameUID && previous.isPaid(at: now) ? previous : .unknown
    }

    static func resolved(_ server: SubscriptionAccessState, pending: Bool) -> SubscriptionAccessState {
        server == .free && pending ? .unknown : server
    }

    /// One additional read only after a known entitlement's actual expiry;
    /// ordinary unknown states, future expiry, and an already-used retry do
    /// not introduce polling or infer a free state.
    static func shouldRetryExpiry(state: SubscriptionAccessState,
                                  knownExpiry: Date?, allowed: Bool,
                                  now: Date = Date()) -> Bool {
        guard allowed, state == .unknown, let knownExpiry else { return false }
        return knownExpiry <= now
    }
}

struct SubscriptionPurchaseIntent: Codable, Equatable {
    let productID: String
    let startedAt: Date
    // Optional for backwards compatibility: old saved intents carry no approval evidence.
    var awaitingApproval: Bool? = nil
}

struct SubscriptionPendingState {
    private(set) var unresolved: [String: SubscriptionPurchaseIntent]
    private var verifying: Set<String> = []

    init(unresolved: [String: SubscriptionPurchaseIntent] = [:]) { self.unresolved = unresolved }

    func isPending(_ key: String) -> Bool { verifying.contains(key) || unresolved[key] != nil }

    mutating func mark(_ key: String, purchase: SubscriptionPurchaseIntent? = nil) {
        verifying.insert(key)
        if let purchase { unresolved[key] = purchase }
    }

    /// Only an explicit user retry of the same product may reuse an ambiguous intent.
    /// A known Apple approval-pending result must wait rather than start a new purchase.
    func retryablePurchase(_ key: String, productID: String) -> SubscriptionPurchaseIntent? {
        guard let intent = unresolved[key], intent.productID == productID, intent.awaitingApproval != true else { return nil }
        return intent
    }

    @discardableResult
    mutating func noteAwaitingApproval(_ key: String, expected: SubscriptionPurchaseIntent) -> Bool {
        guard unresolved[key] == expected else { return false }
        var updated = expected
        updated.awaitingApproval = true
        unresolved[key] = updated
        return true
    }

    /// Called only for a direct Product.purchase success, never for a scan or update.
    /// Verify the exact saved intent, current account and positive foreign ownership evidence.
    @discardableResult
    mutating func completeDirectForeignPurchase(_ key: String, expected: SubscriptionPurchaseIntent,
                                                verifiedSupportedProduct: Bool,
                                                ownership: SubscriptionTransactionOwnership,
                                                keepVerifying: Bool = false) -> Bool {
        guard verifiedSupportedProduct, ownership == .foreign, expected.awaitingApproval != true,
              unresolved[key] == expected else { return false }
        complete(key, definitivePurchase: true, keepVerifying: keepVerifying)
        return true
    }

    func matchesPurchase(_ key: String, productID: String, purchaseDate: Date) -> Bool {
        guard let intent = unresolved[key] else { return false }
        return intent.productID == productID && purchaseDate >= intent.startedAt
    }

    mutating func complete(_ key: String, definitivePurchase: Bool, keepVerifying: Bool = false) {
        if definitivePurchase { unresolved.removeValue(forKey: key) }
        if !keepVerifying { verifying.remove(key) }
    }
}
