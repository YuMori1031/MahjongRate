//
//  StoreKitSubscriptionService.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import StoreKit
import FirebaseAuth
import FirebaseFunctions
import Combine

/// 将来の正式購読経路。承認済みのApple商品・検証サーバー・Info設定が揃うまで
/// コンパイルフラグも実行時フラグも無効。ローカルStoreKit fixtureと交差させない。
@MainActor
final class StoreKitSubscriptionService: ObservableObject {
    static let productIDs = StoreKitPurchaseDraft.ids
    static var configured: Bool {
        #if SUBSCRIPTION_SERVER_STOREKIT
        return Bundle.main.object(forInfoDictionaryKey: "SubscriptionServerPurchaseEnabled") as? Bool == true
            && !StoreKitPurchaseDraft.isLocalFixtureEnabled
        #else
        return false
        #endif
    }

    @Published private(set) var products: [Product] = []
    @Published private(set) var message: String?
    @Published private(set) var isBusy = false
    @Published private(set) var externalRequest: ExternalPurchaseRequest?
    private var intentObservation: Task<Void, Never>?
    private var intentExpiry: Task<Void, Never>?

    /// StoreKitの外部購入要求を受け取るだけ。明示的な商品選択までは課金しない。
    func observePurchaseIntents() {
        guard Self.configured, intentObservation == nil else { return }
        intentObservation = Task { [weak self] in
            for await intent in PurchaseIntent.intents {
                guard !Task.isCancelled, let self else { return }
                let product = intent.product
                guard Self.productIDs.contains(product.id), product.type == .autoRenewable else { continue }
                let uid = Auth.auth().currentUser?.uid
                self.externalRequest = ExternalPurchaseRequest(productID: product.id, intendedUID: uid, receivedAt: Date())
                self.intentExpiry?.cancel()
                self.intentExpiry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(600))
                    guard !Task.isCancelled else { return }
                    self?.dismissExternalRequest()
                }
            }
        }
    }

    func dismissExternalRequest() {
        intentExpiry?.cancel()
        intentExpiry = nil
        externalRequest = nil
    }

    func bindExternalRequest(uid: String?) {
        guard var request = externalRequest else { return }
        guard request.bind(to: uid) else { dismissExternalRequest(); return }
        externalRequest = request
    }

    func confirmExternalRequest(_ product: Product, entitlement: SubscriptionEntitlementReader) async {
        guard let user = try? currentUser(), var request = externalRequest,
              request.productID == product.id, request.bind(to: user.uid) else { dismissExternalRequest(); return }
        guard !isBusy, !entitlement.hasUnresolvedPurchase(for: user.uid) else { return }
        dismissExternalRequest()
        // purchase() rechecks identity, product, issued token and server validation.
        await purchase(product, entitlement: entitlement)
    }
    private var observation: Task<Void, Never>?
    private var reconciliation: Task<Void, Never>?
    private var observedUID: String?
    private var generation = UUID()
    private var inFlightTransactionIDs: Set<UInt64> = []
    private var entitlementScanInFlight = false
    private var restoreSyncInFlight = false

    enum Failure: LocalizedError {
        case unavailable, userChanged, invalidResponse, unverified, wrongAccount, unboundTransaction, wrongProduct, earlierCheckRunning
        var errorDescription: String? {
            switch self {
            case .unavailable: return "購入サービスの設定が完了していません。"
            case .userChanged: return "ログイン状態が変更されました。元のアカウントで再確認してください。"
            case .invalidResponse: return "契約サーバーの確認に失敗しました。後で再試行してください。"
            case .unverified: return "購入の署名を確認できませんでした。"
            case .wrongAccount: return SubscriptionTransactionOwnership.foreignMessage
            case .unboundTransaction: return "購入とアカウントの紐付けを確認できません。サポートへお問い合わせください。"
            case .wrongProduct: return "購入対象の商品が一致しません。"
            case .earlierCheckRunning: return "前のApple確認が継続中です。後で再確認してください。"
            }
        }
    }

    private func currentUser() throws -> FirebaseAuth.User {
        guard Self.configured else { throw Failure.unavailable }
        guard let user = Auth.auth().currentUser, user.isEmailVerified else { throw Failure.userChanged }
        return user
    }

    private func check(_ user: FirebaseAuth.User) throws {
        guard !Task.isCancelled, Auth.auth().currentUser === user,
              Auth.auth().currentUser?.uid == user.uid, user.isEmailVerified else { throw Failure.userChanged }
    }

    private func issueToken(for user: FirebaseAuth.User) async throws -> UUID {
        try check(user)
        let token = try await SubscriptionDeadline.run(seconds: 12) {
            let response = try await Functions.functions(region: "asia-northeast2")
                .httpsCallable("issueSubscriptionAccountToken").call([String: String]())
            guard let fields = response.data as? [String: Any],
                  let raw = fields["appAccountToken"] as? String, let token = UUID(uuidString: raw) else {
                throw Failure.invalidResponse
            }
            return token
        }
        try check(user)
        return token
    }

    func loadProducts() async {
        products = []
        guard Self.configured, let user = try? currentUser() else { return }
        do {
            let fetched = try await SubscriptionDeadline.run(seconds: 12) {
                try await Product.products(for: Self.productIDs)
            }
            try check(user)
            products = fetched.filter { Self.productIDs.contains($0.id) && $0.type == .autoRenewable }
                .sorted { $0.id == StoreKitPurchaseDraft.monthlyID && $1.id != StoreKitPurchaseDraft.monthlyID }
            if products.isEmpty { message = "購入可能な商品を取得できませんでした。" }
        } catch { if Auth.auth().currentUser === user { message = error.localizedDescription } }
    }

    func purchase(_ product: Product, entitlement: SubscriptionEntitlementReader) async {
        await performPurchase(product, entitlement: entitlement, retry: nil)
    }

    /// Explicit confirmation in the subscription screen only. Retain the previous intent's
    /// product and creation time; no background task or external request may retry a purchase.
    func retryPendingPurchase(_ product: Product, expectedUID: String, expected: SubscriptionPurchaseIntent,
                              entitlement: SubscriptionEntitlementReader) async {
        guard Auth.auth().currentUser?.uid == expectedUID,
              entitlement.retryablePurchase(uid: expectedUID, productID: product.id) == expected else { return }
        await performPurchase(product, entitlement: entitlement, retry: (expectedUID, expected))
    }

    private func performPurchase(_ product: Product, entitlement: SubscriptionEntitlementReader,
                                 retry: (uid: String, intent: SubscriptionPurchaseIntent)?) async {
        guard !isBusy else { return }
        if retry == nil && entitlement.hasUnresolvedPurchase(for: Auth.auth().currentUser?.uid) {
            message = "購入を確認中です。契約状態を再確認してください。"; return
        }
        let operationUID = Auth.auth().currentUser?.uid
        isBusy = true; defer { isBusy = false }
        do {
            let user = try currentUser()
            guard Self.productIDs.contains(product.id), product.type == .autoRenewable else { throw Failure.wrongProduct }
            let token = try await issueToken(for: user)
            try check(user)
            let intent: SubscriptionPurchaseIntent
            if let retry {
                guard retry.uid == user.uid,
                      entitlement.retryablePurchase(uid: user.uid, productID: product.id) == retry.intent else {
                    throw Failure.earlierCheckRunning
                }
                intent = retry.intent
                entitlement.markVerificationPending(uid: user.uid)
            } else {
                guard let started = entitlement.markVerificationPending(uid: user.uid, purchaseProductID: product.id) else {
                    throw Failure.earlierCheckRunning
                }
                intent = started
            }
            let result = try await product.purchase(options: [.appAccountToken(token)])
            try check(user) // Apple purchase sheet may outlive the signed-in account.
            switch result {
            case .success(let verification):
                // A direct, verified StoreKit result tied to a different account is a
                // definite rejection of this explicit attempt, not an unresolved charge.
                // Do not send its JWS, finish it, or infer the caller's entitlement locally.
                if case .verified(let transaction) = verification,
                   Self.productIDs.contains(transaction.productID), transaction.productType == .autoRenewable,
                   SubscriptionTransactionOwnership.classify(transactionToken: transaction.appAccountToken, currentToken: token) == .foreign {
                    _ = entitlement.completeDirectForeignPurchase(uid: user.uid, expected: intent,
                        verifiedSupportedProduct: true, ownership: .foreign, keepVerifying: entitlementScanInFlight)
                    await entitlement.refresh(uid: user.uid)
                    try check(user)
                    message = SubscriptionTransactionOwnership.foreignMessage
                    return
                }
                // On a retry, a current account's older or different receipt may sync but
                // cannot resolve the original ambiguous intent; matching date/product is required.
                if try await synchronize(verification, user: user, token: token, entitlement: entitlement,
                                         definitivePurchase: retry == nil), !entitlement.hasUnresolvedPurchase(for: user.uid) {
                    message = "購入情報をサーバーで確認しました。契約状態をご確認ください。"
                } else {
                    message = "購入を確認中です。後で契約状態を再確認してください。"
                }
            case .pending:
                entitlement.noteAwaitingApproval(uid: user.uid, expected: intent)
                message = "購入の承認待ちです。Appleでの承認後に契約状態を再確認してください。"
            case .userCancelled:
                // Cancelling the new sheet does not disprove an older purchase intent.
                entitlement.completeVerification(uid: user.uid, definitivePurchaseResult: retry == nil,
                                                 keepVerifying: entitlementScanInFlight)
                await entitlement.refresh(uid: user.uid)
                try check(user)
                message = retry == nil ? "購入をキャンセルしました。" : "再試行をキャンセルしました。前の購入確認は継続しています。"
            @unknown default: throw Failure.unverified
            }
        } catch {
            if Auth.auth().currentUser?.uid == operationUID { message = error.localizedDescription }
        }
    }

    /// 署名検証済みtransactionのみ送信。ローカル状態で管理機能を解除しない。
    /// 同じ取引への同時再試行を抑え、サーバー受付応答までfinishしない。
    @discardableResult
    private func synchronize(_ verification: VerificationResult<Transaction>, user: FirebaseAuth.User,
                             token: UUID, entitlement: SubscriptionEntitlementReader,
                             definitivePurchase: Bool = false) async throws -> Bool {
        try check(user)
        guard case let .verified(transaction) = verification else { throw Failure.unverified }
        guard Self.productIDs.contains(transaction.productID), transaction.productType == .autoRenewable else { return false }
        switch SubscriptionTransactionOwnership.classify(transactionToken: transaction.appAccountToken, currentToken: token) {
        case .current: break
        case .foreign: throw Failure.wrongAccount
        case .unbound: throw Failure.unboundTransaction
        }
        guard inFlightTransactionIDs.insert(transaction.id).inserted else { return false }
        defer { inFlightTransactionIDs.remove(transaction.id) }
        entitlement.markVerificationPending(uid: user.uid)
        try await SubscriptionDeadline.run(seconds: 12) {
            let response = try await Functions.functions(region: "asia-northeast2")
                .httpsCallable("syncSubscriptionTransaction").call(["signedTransactionInfo": verification.jwsRepresentation])
            guard let fields = response.data as? [String: Any], let status = fields["status"] as? String,
                  ["active", "grace", "expired", "billingRetry", "revoked"].contains(status),
                  let valid = fields["validUntilMillis"] as? NSNumber,
                  valid.doubleValue.isFinite else { throw Failure.invalidResponse }
        }
        try check(user)
        // Older unrelated entitlements cannot resolve a pending new purchase.
        let matched = entitlement.matchesUnresolvedPurchase(uid: user.uid,
            productID: transaction.productID, purchaseDate: transaction.purchaseDate)
        entitlement.completeVerification(uid: user.uid,
            definitivePurchaseResult: definitivePurchase || matched, keepVerifying: entitlementScanInFlight)
        await entitlement.refresh(uid: user.uid)
        try check(user)
        try await SubscriptionDeadline.run(seconds: 12) { await transaction.finish() }
        return true
    }

    /// 端末上の所有資格をサーバーへ再照合する。ローカルStoreKitのfixtureは対象外。
    private func syncCurrentEntitlements(user: FirebaseAuth.User, token: UUID,
                                        entitlement: SubscriptionEntitlementReader, generation: UUID? = nil) async throws -> Bool {
        guard !entitlementScanInFlight else { throw Failure.earlierCheckRunning }
        return try await SubscriptionDeadline.run(seconds: 30) {
            guard !self.entitlementScanInFlight else { throw Failure.earlierCheckRunning }
            self.entitlementScanInFlight = true
            defer { self.entitlementScanInFlight = false }
            var sawForeign = false
            for await verification in Transaction.currentEntitlements {
                if let generation, self.generation != generation { throw Failure.userChanged }
                try self.check(user)
                guard case .verified(let transaction) = verification else { throw Failure.unverified }
                guard Self.productIDs.contains(transaction.productID), transaction.productType == .autoRenewable else { continue }
                switch SubscriptionTransactionOwnership.classify(transactionToken: transaction.appAccountToken, currentToken: token) {
                case .foreign:
                    // Do not send or finish a different UID's verified transaction.
                    sawForeign = true
                    continue
                case .unbound: throw Failure.unboundTransaction
                case .current: break
                }
                guard try await self.synchronize(verification, user: user, token: token, entitlement: entitlement) else {
                    throw Failure.earlierCheckRunning
                }
            }
            return sawForeign
        }
    }

    /// Explicit recheck/restore can recover a matching current-account transaction even if
    /// it is no longer a current entitlement (e.g. already expired in Sandbox).
    /// A foreign, unbound, old or unverified result is never proof that the pending intent failed.
    private func recoverPendingLatest(user: FirebaseAuth.User, token: UUID,
                                      entitlement: SubscriptionEntitlementReader, revision: UUID? = nil) async throws {
        guard let intent = entitlement.unresolvedPurchase(for: user.uid), Self.productIDs.contains(intent.productID) else { return }
        let latest = try await SubscriptionDeadline.run(seconds: 12) {
            await Transaction.latest(for: intent.productID)
        }
        if let revision, generation != revision { throw Failure.userChanged }
        try check(user)
        guard entitlement.unresolvedPurchase(for: user.uid) == intent, let latest else { return }
        guard case .verified(let transaction) = latest else { throw Failure.unverified }
        guard transaction.productID == intent.productID, transaction.productType == .autoRenewable,
              entitlement.matchesUnresolvedPurchase(uid: user.uid, productID: transaction.productID,
                                                    purchaseDate: transaction.purchaseDate) else { return }
        guard SubscriptionTransactionOwnership.classify(transactionToken: transaction.appAccountToken, currentToken: token) == .current else { return }
        // Only own, matching, signed information can reach the existing server verification/finish path.
        guard try await synchronize(latest, user: user, token: token, entitlement: entitlement) else {
            throw Failure.earlierCheckRunning
        }
    }

    func restore(entitlement: SubscriptionEntitlementReader) async {
        guard !isBusy else { return }
        let operationUID = Auth.auth().currentUser?.uid
        isBusy = true; defer { isBusy = false }
        do {
            let user = try currentUser()
            let token = try await issueToken(for: user)
            try check(user)
            entitlement.markVerificationPending(uid: user.uid)
            guard !restoreSyncInFlight else { throw Failure.earlierCheckRunning }
            try await SubscriptionDeadline.run(seconds: 30) {
                guard !self.restoreSyncInFlight else { throw Failure.earlierCheckRunning }
                self.restoreSyncInFlight = true
                defer { self.restoreSyncInFlight = false }
                try await AppStore.sync()
            }
            try check(user)
            let sawForeign = try await syncCurrentEntitlements(user: user, token: token, entitlement: entitlement)
            try await recoverPendingLatest(user: user, token: token, entitlement: entitlement)
            // Only a completed scan clears the transient verifying flag. A
            // pending purchase intent is deliberately retained. Server read
            // is still required before the UI may display free or paid.
            entitlement.completeVerification(uid: user.uid, definitivePurchaseResult: false)
            await entitlement.refresh(uid: user.uid)
            try check(user)
            message = entitlement.hasUnresolvedPurchase(for: user.uid) ?
                "前の購入確認を継続しています。購入時のApple Accountと雀レートアカウントをご確認ください。" :
                (sawForeign ? SubscriptionTransactionOwnership.foreignMessage :
                    "復元の確認を行いました。現在の契約状態をご確認ください。")
        } catch {
            if Auth.auth().currentUser?.uid == operationUID { message = error.localizedDescription }
        }
    }

    /// 再確認は購入を開始しない。初回scan失敗後も明示的に再試行できる。
    func recheck(entitlement: SubscriptionEntitlementReader) async {
        guard !isBusy else { return }
        isBusy = true; defer { isBusy = false }
        reconciliation?.cancel()
        reconciliation = nil
        guard let user = try? currentUser() else { return }
        await reconcile(user: user, entitlement: entitlement, revision: generation, recoverPendingHistory: true)
    }

    private func reconcile(user: FirebaseAuth.User, entitlement: SubscriptionEntitlementReader,
                           revision: UUID, recoverPendingHistory: Bool = false) async {
        entitlement.markVerificationPending(uid: user.uid)
        do {
            let token = try await issueToken(for: user)
            guard generation == revision else { return }
            let sawForeign = try await syncCurrentEntitlements(user: user, token: token, entitlement: entitlement, generation: revision)
            guard generation == revision else { return }
            if recoverPendingHistory {
                try await recoverPendingLatest(user: user, token: token, entitlement: entitlement, revision: revision)
                guard generation == revision else { return }
            }
            try check(user)
            entitlement.completeVerification(uid: user.uid, definitivePurchaseResult: false)
            await entitlement.refresh(uid: user.uid)
            if generation == revision && !Task.isCancelled {
                message = entitlement.hasUnresolvedPurchase(for: user.uid) ?
                    "前の購入確認を継続しています。購入時のApple Accountと雀レートアカウントをご確認ください。" :
                    (sawForeign ? SubscriptionTransactionOwnership.foreignMessage : nil)
            }
        } catch {
            if generation == revision && !Task.isCancelled && Auth.auth().currentUser?.uid == user.uid {
                message = error.localizedDescription
                await entitlement.refresh(uid: user.uid)
            }
        }
    }

    /// A long-lived update watcher is separate from the bounded initial scan.
    /// Initial lookup failure therefore never terminates the update watcher.
    func observe(uid: String?, entitlement: SubscriptionEntitlementReader) {
        observation?.cancel()
        reconciliation?.cancel()
        observation = nil
        reconciliation = nil
        generation = UUID()
        observedUID = uid
        bindExternalRequest(uid: uid)
        products = []
        message = nil
        guard Self.configured, let uid, let user = try? currentUser(), uid == user.uid else { return }
        let revision = generation
        entitlement.markVerificationPending(uid: uid)
        observation = Task { [weak self] in
            guard let self else { return }
            for await update in Transaction.updates {
                guard self.generation == revision else { return }
                do {
                    try self.check(user)
                    guard case let .verified(transaction) = update else {
                        entitlement.markVerificationPending(uid: user.uid)
                        self.message = Failure.unverified.localizedDescription
                        continue
                    }
                    guard Self.productIDs.contains(transaction.productID) else { continue }
                    let token = try await self.issueToken(for: user)
                    guard self.generation == revision else { return }
                    switch SubscriptionTransactionOwnership.classify(transactionToken: transaction.appAccountToken, currentToken: token) {
                    case .foreign:
                        self.message = SubscriptionTransactionOwnership.foreignMessage
                        continue
                    case .unbound:
                        entitlement.markVerificationPending(uid: user.uid)
                        throw Failure.unboundTransaction
                    case .current: break
                    }
                    _ = try await self.synchronize(update, user: user, token: token, entitlement: entitlement)
                } catch {
                    if self.generation == revision && !Task.isCancelled {
                        self.message = error.localizedDescription
                    }
                }
            }
        }
        reconciliation = Task { [weak self] in
            await self?.reconcile(user: user, entitlement: entitlement, revision: revision)
        }
    }
}
