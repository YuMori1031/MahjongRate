//
//  SubscriptionOfferPresentation.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 購入画面ではStoreKit取得値からのみ料金・期間を組み立てる。未確定の試用は広告しない。
struct SubscriptionOfferPresentation {
    enum Unit: String { case day = "日", week = "週間", month = "か月", year = "年" }

    static func duration(value: Int, unit: Unit, count: Int = 1) -> String? {
        guard value > 0, count > 0 else { return nil }
        let (total, overflow) = value.multipliedReportingOverflow(by: count)
        guard !overflow else { return nil }
        return "\(total)\(unit.rawValue)"
    }

    static func renewal(price: String, period: String?) -> String? {
        guard !price.isEmpty, let period, !period.isEmpty else { return nil }
        return "\(price) / \(period)（自動更新）"
    }

    static func trial(eligible: Bool?, isFreeTrial: Bool, duration: String?, renewal: String?) -> String? {
        guard eligible == true, isFreeTrial, let duration, !duration.isEmpty, let renewal else { return nil }
        return "\(duration)無料体験。その後 \(renewal)"
    }
}

/// 外部からの購入要求は購入を開始しない。未ログイン時のみ保留し、
/// 一度表示対象になったアカウントから切り替わった要求は破棄する。
struct ExternalPurchaseRequest: Equatable {
    let productID: String
    private(set) var intendedUID: String?
    let receivedAt: Date

    mutating func bind(to uid: String?, now: Date = Date()) -> Bool {
        guard now.timeIntervalSince(receivedAt) >= 0,
              now.timeIntervalSince(receivedAt) <= 600 else { return false }
        if let intendedUID { return uid == intendedUID }
        intendedUID = uid
        return true
    }
}
