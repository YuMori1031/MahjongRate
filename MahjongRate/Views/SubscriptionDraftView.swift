//
//  SubscriptionDraftView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI
import FirebaseAuth
import StoreKit

/// 広告非表示の購読契約の表示と購入画面。契約はサーバーで検証する。
struct SubscriptionDraftView: View {
    @EnvironmentObject private var entitlement: SubscriptionEntitlementReader
    @EnvironmentObject private var purchaseService: StoreKitSubscriptionService
    @ObservedObject private var auth = AuthViewModel.shared
    @State private var products: [Product] = []
    @State private var busy = false
    @State private var message: String?
    @State private var localFixtureToken = UUID()
    @State private var trialLabels: [String: String] = [:]
    @State private var trialUID: String?
    @State private var trialGeneration = UUID()
    @State private var showRetryConfirmation = false
    @State private var pendingRetryTarget: PendingRetryTarget?

    private struct PendingRetryTarget {
        let product: Product
        let uid: String
        let intent: SubscriptionPurchaseIntent
    }

    var body: some View {
        List {
            Section("現在の契約") {
                switch entitlement.state(for: auth.user?.uid) {
                case .unknown: Text("契約状態を確認できません。再試行してください。").foregroundStyle(.secondary)
                case .free: Text("無料プラン")
                case .paid(let until):
                    Text("プレミアム・広告非表示（サーバー確認済み）")
                    Text("有効期限: \(until.formatted())")
                }
                Button("契約状態を再確認") {
                    Task {
                        if StoreKitSubscriptionService.configured {
                            await purchaseService.recheck(entitlement: entitlement)
                        } else {
                            await entitlement.refresh(uid: auth.user?.uid)
                        }
                    }
                }.disabled(purchaseService.isBusy)
                if let message = purchaseService.message ?? message {
                    Text(message).foregroundStyle(.secondary)
                }
                if StoreKitSubscriptionService.configured,
                   let uid = auth.user?.uid, let intent = entitlement.unresolvedPurchase(for: uid) {
                    if intent.awaitingApproval == true {
                        Text("Appleで購入の承認を待っています。承認後に契約状態を再確認してください。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("前の購入を確認中です。購入時のApple Accountと雀レートアカウントを確認し、契約状態を再確認または購入を復元してください。")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let product = purchaseService.products.first(where: { $0.id == intent.productID }),
                           let renewal = renewalLabel(product) {
                            Button {
                                pendingRetryTarget = PendingRetryTarget(product: product, uid: uid, intent: intent)
                                showRetryConfirmation = true
                            } label: {
                                VStack(alignment: .leading) {
                                    Text("同じ商品の購入確認を再試行")
                                    Text("\(product.displayName)、\(renewal)").font(.footnote).foregroundStyle(.secondary)
                                }
                            }.disabled(purchaseService.isBusy)
                        }
                    }
                }
                Text("プレミアムの購読中は広告が表示されません。無料プランでも記録の作成・管理など、所属と役割に応じた同じ機能を利用できます。")
                    .font(.footnote)
            }
            if let request = purchaseService.externalRequest,
               request.intendedUID == auth.user?.uid,
               let product = purchaseService.products.first(where: { $0.id == request.productID }),
               let renewal = renewalLabel(product) {
                Section("App Storeからの購入リクエスト") {
                    Text(product.displayName)
                    Text(renewal)
                    if trialUID == auth.user?.uid, let trial = trialLabels[product.id] { Text(trial) }
                    Text("現在ログインしている雀レートのアカウントに契約を紐付けます。アカウントと価格を確認してください。")
                    if let email = Auth.auth().currentUser?.email { Text(email).font(.footnote) }
                    Button("このアカウントで購入する") {
                        Task { await purchaseService.confirmExternalRequest(product, entitlement: entitlement) }
                    }.disabled(purchaseService.isBusy)
                    Button("キャンセル", role: .cancel) { purchaseService.dismissExternalRequest() }
                }
            }
            Section("プレミアム（広告非表示）") {
                if StoreKitSubscriptionService.configured {
                    ForEach(purchaseService.products, id: \.id) { product in
                        Button {
                            Task {
                                clearTrialLabels()
                                await purchaseService.purchase(product, entitlement: entitlement)
                                await refreshTrialLabels()
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(product.displayName)
                                if let renewal = renewalLabel(product) {
                                    Text(renewal).font(.headline)
                                    if trialUID == auth.user?.uid, let trial = trialLabels[product.id] {
                                        Text(trial).font(.subheadline)
                                    }
                                } else {
                                    Text("料金・更新期間を確認できません").foregroundStyle(.secondary)
                                }
                            }
                        }.disabled(purchaseService.isBusy || renewalLabel(product) == nil ||
                                    entitlement.hasUnresolvedPurchase(for: auth.user?.uid))
                    }
                    if purchaseService.products.isEmpty { Text("購入可能な商品を取得できませんでした。") }
                    Button("購入を復元") {
                        Task {
                            clearTrialLabels()
                            await purchaseService.restore(entitlement: entitlement)
                            await refreshTrialLabels()
                        }
                    }.disabled(purchaseService.isBusy)
                } else if StoreKitPurchaseDraft.isLocalFixtureEnabled {
                    ForEach(products, id: \.id) { product in
                        Button {
                            Task { await purchase(product) }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(product.displayName)
                                Text(renewalLabel(product) ?? "料金・更新期間を確認できません").font(.headline)
                            }
                        }.disabled(busy || renewalLabel(product) == nil)
                    }
                    Button("購入を復元") { Task { await restore() } }.disabled(busy)
                } else {
                    Text("月額500円 / 年額5,000円（設定予定）")
                    Text("自動更新購読です。")
                    Text("購入サービスは準備中です。現在この画面から課金することはできません。")
                    Button("購入を復元") {}.disabled(true)
                }
                Text("自動更新購読です。更新前にApple Accountのサブスクリプション設定から解約できます。購入前にAppleの確認画面で実際の料金・期間・更新条件をご確認ください。")
                    .font(.footnote)
            }
            Section {
                Link("プライバシーポリシー", destination: URL(string: "https://www.yumori.dev/privacy/mahjongrate/v3/")!)
                Link("利用規約（Apple標準EULA）", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                Link("販売条件・特定商取引法に基づく表記", destination: URL(string: "https://www.yumori.dev/terms/mahjongrate/")!)
                Link("お問い合わせ", destination: ContentSafety.supportURL)
            }
        }
        .navigationTitle("プレミアム")
        .alert("同じ商品の購入を再試行しますか？", isPresented: $showRetryConfirmation, presenting: pendingRetryTarget) { target in
            Button("Appleの購入画面を開く") {
                Task {
                    clearTrialLabels()
                    await purchaseService.retryPendingPurchase(target.product, expectedUID: target.uid, expected: target.intent,
                                                              entitlement: entitlement)
                    await refreshTrialLabels()
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { target in
            Text("\(target.product.displayName) のApple購入確認画面が再度開きます。購入が成立すると料金が発生する場合があります。前の購入がAppleで承認待ちの場合は、再試行せず承認をお待ちください。購入時と同じアカウントをご確認ください。")
        }
        .task(id: auth.user?.uid) {
            clearTrialLabels()
            if StoreKitSubscriptionService.configured {
                await purchaseService.loadProducts()
                guard !Task.isCancelled else { return }
                await refreshTrialLabels()
                return
            }
            guard StoreKitPurchaseDraft.isLocalFixtureEnabled else { return }
            do { products = try await StoreKitPurchaseDraft.products() }
            catch { message = error.localizedDescription }
        }
    }

    private func renewalLabel(_ product: Product) -> String? {
        guard let subscription = product.subscription else { return nil }
        return SubscriptionOfferPresentation.renewal(price: product.displayPrice,
            period: periodLabel(subscription.subscriptionPeriod))
    }

    private func periodLabel(_ period: Product.SubscriptionPeriod, count: Int = 1) -> String? {
        let unit: SubscriptionOfferPresentation.Unit
        switch period.unit {
        case .day: unit = .day
        case .week: unit = .week
        case .month: unit = .month
        case .year: unit = .year
        @unknown default: return nil
        }
        return SubscriptionOfferPresentation.duration(value: period.value, unit: unit, count: count)
    }

    private func clearTrialLabels() {
        trialGeneration = UUID()
        trialLabels = [:]
        trialUID = nil
    }

    /// 購入可能商品は先に表示し、StoreKitの適格性が確定した時だけ無料体験を案内する。
    private func refreshTrialLabels() async {
        clearTrialLabels()
        let revision = trialGeneration
        guard StoreKitSubscriptionService.configured, let user = Auth.auth().currentUser,
              user.isEmailVerified, auth.user?.uid == user.uid else { return }
        for product in purchaseService.products {
            guard let subscription = product.subscription, let offer = subscription.introductoryOffer,
                  offer.paymentMode == .freeTrial else { continue }
            let eligible = await subscription.isEligibleForIntroOffer
            guard !Task.isCancelled, revision == trialGeneration,
                  Auth.auth().currentUser === user, auth.user?.uid == user.uid, user.isEmailVerified else { return }
            if let trial = SubscriptionOfferPresentation.trial(eligible: eligible, isFreeTrial: true,
                duration: periodLabel(offer.period, count: offer.periodCount), renewal: renewalLabel(product)) {
                trialUID = user.uid
                trialLabels[product.id] = trial
            }
        }
    }

    private func purchase(_ product: Product) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { message = try await StoreKitPurchaseDraft.purchase(product, localFixtureAccountToken: localFixtureToken) }
        catch { message = error.localizedDescription }
        await entitlement.refresh(uid: auth.user?.uid)
    }

    private func restore() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { message = try await StoreKitPurchaseDraft.restore() }
        catch { message = error.localizedDescription }
        await entitlement.refresh(uid: auth.user?.uid)
    }
}
