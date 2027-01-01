//
//  SubscriptionEntitlementReader.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import CryptoKit
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import Combine

/// 本人のサーバー専用文書のみ取得。広告表示とUIのための状態。
@MainActor
final class SubscriptionEntitlementReader: ObservableObject {
    @Published private(set) var state: SubscriptionAccessState = .unknown
    @Published private(set) var observedUID: String?
    private var serial = UUID()
    private var observedScope: RecordQueryScope?
    private static let unresolvedKey = "MahjongRate.subscription.unresolved.v1"
    private var pending = SubscriptionPendingState(unresolved:
        (try? JSONDecoder().decode([String: SubscriptionPurchaseIntent].self,
            from: UserDefaults.standard.data(forKey: SubscriptionEntitlementReader.unresolvedKey) ?? Data())) ?? [:])
    private let expiryWake = SubscriptionExpiryWake()

    // ローカルの確認中状態だけを保持。UIDのハッシュ、取引/トークン/秘密なし。
    private func pendingKey(_ uid: String) -> String {
        let scope = (FirebaseApp.app()?.options.projectID ?? "unknown") + ":" + uid
        return SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func state(for uid: String?) -> SubscriptionAccessState {
        guard let uid, observedUID == uid else { return .unknown }
        return state
    }

    func hasUnresolvedPurchase(for uid: String?) -> Bool {
        guard let uid else { return false }
        return pending.unresolved[pendingKey(uid)] != nil
    }

    func unresolvedPurchase(for uid: String?) -> SubscriptionPurchaseIntent? {
        guard let uid, Auth.auth().currentUser?.uid == uid else { return nil }
        return pending.unresolved[pendingKey(uid)]
    }

    func retryablePurchase(uid: String, productID: String) -> SubscriptionPurchaseIntent? {
        guard Auth.auth().currentUser?.uid == uid else { return nil }
        return pending.retryablePurchase(pendingKey(uid), productID: productID)
    }

    @discardableResult
    func markVerificationPending(uid: String, purchaseProductID: String? = nil) -> SubscriptionPurchaseIntent? {
        guard Auth.auth().currentUser?.uid == uid else { return nil }
        let key = pendingKey(uid)
        let intent = purchaseProductID.map { SubscriptionPurchaseIntent(productID: $0, startedAt: Date()) }
        // Never replace a prior unresolved purchase, even if another task raced this operation.
        if intent != nil && pending.unresolved[key] != nil { return nil }
        pending.mark(key, purchase: intent)
        if intent != nil { persistPending() }
        if observedUID == uid && !state.isPaid() { state = .unknown }
        return intent
    }

    func noteAwaitingApproval(uid: String, expected: SubscriptionPurchaseIntent) {
        guard Auth.auth().currentUser?.uid == uid else { return }
        if pending.noteAwaitingApproval(pendingKey(uid), expected: expected) { persistPending() }
    }

    func completeDirectForeignPurchase(uid: String, expected: SubscriptionPurchaseIntent,
                                       verifiedSupportedProduct: Bool, ownership: SubscriptionTransactionOwnership,
                                       keepVerifying: Bool = false) -> Bool {
        guard Auth.auth().currentUser?.uid == uid else { return false }
        let completed = pending.completeDirectForeignPurchase(pendingKey(uid), expected: expected,
            verifiedSupportedProduct: verifiedSupportedProduct, ownership: ownership, keepVerifying: keepVerifying)
        if completed { persistPending() }
        return completed
    }

    func completeVerification(uid: String, definitivePurchaseResult: Bool = true, keepVerifying: Bool = false) {
        guard Auth.auth().currentUser?.uid == uid else { return }
        pending.complete(pendingKey(uid), definitivePurchase: definitivePurchaseResult, keepVerifying: keepVerifying)
        if definitivePurchaseResult { persistPending() }
    }

    func matchesUnresolvedPurchase(uid: String, productID: String, purchaseDate: Date) -> Bool {
        pending.matchesPurchase(pendingKey(uid), productID: productID, purchaseDate: purchaseDate)
    }

    private func persistPending() {
        if pending.unresolved.isEmpty { UserDefaults.standard.removeObject(forKey: Self.unresolvedKey) }
        else if let data = try? JSONEncoder().encode(pending.unresolved) {
            UserDefaults.standard.set(data, forKey: Self.unresolvedKey)
        }
    }

    private enum Lookup: Sendable {
        case missing, invalid, row(SubscriptionEntitlementRow)
    }

    func refresh(uid: String?, knownExpiry: Date? = nil, allowExpiryRetry: Bool = false) async {
        let generation = UUID()
        let sameUID = observedUID == uid && uid != nil
        var previous = SubscriptionRefreshPolicy.checking(previous: state, sameUID: sameUID)
        if !sameUID { observedScope = nil }
        serial = generation
        expiryWake.cancel()
        observedUID = uid
        state = previous
        guard let uid, let user = Auth.auth().currentUser, user.uid == uid else { state = .unknown; return }
        do {
            let scope = try await SubscriptionDeadline.run(seconds: 5) {
                let token = try await user.getIDTokenResult()
                return try RecordQueryScope(claims: token.claims)
            }
            guard serial == generation, !Task.isCancelled,
                  Auth.auth().currentUser === user else { return }
            if observedScope != scope {
                // A scope transition may not retain the prior domain's paid snapshot.
                observedScope = scope
                previous = .unknown
                state = .unknown
            }
            let lookup = try await SubscriptionDeadline.run(seconds: 12) {
                let snap = try await Firestore.firestore().collection(scope.subscriptionEntitlementsCollection)
                    .document(uid).getDocument(source: .server)
                guard snap.exists else { return Lookup.missing }
                guard let data = snap.data(), Set(data.keys) == ["schemaVersion", "uid", "status", "validUntil", "verifiedAt"],
                      let version = data["schemaVersion"] as? Int,
                      let storedUID = data["uid"] as? String,
                      let status = data["status"] as? String,
                      let valid = data["validUntil"] as? Timestamp,
                      let verified = data["verifiedAt"] as? Timestamp else { return Lookup.invalid }
                return Lookup.row(SubscriptionEntitlementRow(schemaVersion: version, uid: storedUID,
                    status: status, validUntil: valid.dateValue(), verifiedAt: verified.dateValue()))
            }
            guard serial == generation, !Task.isCancelled, Auth.auth().currentUser?.uid == uid else { return }
            let next: SubscriptionAccessState
            switch lookup {
            case .missing: next = .free
            case .invalid: next = .unknown
            case .row(let row): next = row.displayState(for: uid, at: Date())
            }
            state = SubscriptionRefreshPolicy.resolved(next, pending: pending.isPending(pendingKey(uid)))
        } catch {
            guard serial == generation, !Task.isCancelled, Auth.auth().currentUser === user else { return }
            if error is RecordQueryScope.ClaimError {
                observedScope = nil
                previous = .unknown
            }
            // transient error retains only same UID's previously confirmed,
            // unexpired paid state, never guesses free from an error/cache.
            state = SubscriptionRefreshPolicy.checking(previous: previous, sameUID: true)
        }
        if case let .paid(until) = state {
            let interval = min(max(until.timeIntervalSinceNow, 0), 60 * 60 * 24 * 366)
            expiryWake.schedule(after: interval) { [weak self] in
                guard let self, !Task.isCancelled, self.serial == generation,
                      self.observedUID == uid, Auth.auth().currentUser?.uid == uid else { return }
                await self.refresh(uid: uid, knownExpiry: until, allowExpiryRetry: true)
            }
        } else if SubscriptionRefreshPolicy.shouldRetryExpiry(state: state, knownExpiry: knownExpiry,
                                                               allowed: allowExpiryRetry) {
            // Allow a just-issued expiry/renewal notification to settle.
            // Never infer free from failure, nor schedule a second retry.
            expiryWake.schedule(after: 3) { [weak self] in
                guard let self, !Task.isCancelled, self.serial == generation,
                      self.observedUID == uid, Auth.auth().currentUser?.uid == uid else { return }
                await self.refresh(uid: uid)
            }
        }
    }
}
