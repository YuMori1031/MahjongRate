//
//  StoreKitPurchaseDraft.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import StoreKit

/// 仮商品。ASC未登録、リリースには購入経路を含めず、明示されたLocal StoreKit fixture専用。
enum StoreKitPurchaseDraft {
    static let monthlyID = "dev.yumori.MahjongRate.subscription.monthly"
    static let yearlyID = "dev.yumori.MahjongRate.subscription.yearly"
    static let ids = [monthlyID, yearlyID]

    static var isLocalFixtureEnabled: Bool {
        #if DEBUG && SUBSCRIPTION_LOCAL_STOREKIT
        ProcessInfo.processInfo.arguments.contains("-LocalStoreKitSimulation")
        #else
        false
        #endif
    }

    enum Failure: LocalizedError {
        case notConfigured, unverified, unexpectedProduct
        var errorDescription: String? {
            switch self {
            case .notConfigured: return "購入サービスの設定・検証がまだ完了していません。"
            case .unverified: return "購入結果を確認できませんでした。"
            case .unexpectedProduct: return "購入対象の商品が一致しません。"
            }
        }
    }

    static func products() async throws -> [Product] {
        #if DEBUG && SUBSCRIPTION_LOCAL_STOREKIT
        guard isLocalFixtureEnabled else { throw Failure.notConfigured }
        return try await Product.products(for: ids).sorted { $0.id == monthlyID && $1.id != monthlyID }
        #else
        throw Failure.notConfigured
        #endif
    }

    /// App Store Server側の購読検証・UID/token bindingは未実装なので、本番用に実行しない。
    /// fixture成功でも server entitlement を作成せず、購入済みの管理権限を付けない。
    static func purchase(_ product: Product, localFixtureAccountToken: UUID) async throws -> String {
        #if DEBUG && SUBSCRIPTION_LOCAL_STOREKIT
        guard isLocalFixtureEnabled, ids.contains(product.id) else { throw Failure.notConfigured }
        switch try await product.purchase(options: [.appAccountToken(localFixtureAccountToken)]) {
        case .success(let verification):
            guard case .verified(let transaction) = verification else { throw Failure.unverified }
            guard transaction.productID == product.id else { throw Failure.unexpectedProduct }
            // fixtureの取引を署名文字列として扱えても、本番権限の証明にはならない。
            // 実装時は正規サーバー確認後にのみfinishする。
            return "ローカル購入確認済み。サーバー契約検証は未実装のため権限は付与されません。"
        case .pending: return "購入の承認待ちです。"
        case .userCancelled: return "購入をキャンセルしました。"
        @unknown default: throw Failure.unverified
        }
        #else
        throw Failure.notConfigured
        #endif
    }

    static func restore() async throws -> String {
        #if DEBUG && SUBSCRIPTION_LOCAL_STOREKIT
        guard isLocalFixtureEnabled else { throw Failure.notConfigured }
        try await AppStore.sync()
        return "復元確認。サーバー契約検証は未実装のため権限は付与されません。"
        #else
        throw Failure.notConfigured
        #endif
    }
}
