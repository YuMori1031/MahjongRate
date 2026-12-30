//
//  SubscriptionDisplayPolicy.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 表示・広告の状態のみ。サーバー側Rules/Callableが管理者権限を必ず再判定する。
enum SubscriptionAccessState: Equatable, Sendable {
    case unknown
    case free
    case paid(validUntil: Date)

    var mayShowAds: Bool { self == .free }

    func isPaid(at now: Date = Date()) -> Bool {
        if case let .paid(validUntil) = self { return validUntil > now }
        return false
    }
}

struct SubscriptionEntitlementRow: Sendable {
    let schemaVersion: Int
    let uid: String
    let status: String
    let validUntil: Date
    let verifiedAt: Date

    func displayState(for uid: String, at now: Date) -> SubscriptionAccessState {
        guard !uid.isEmpty, schemaVersion == 1, self.uid == uid,
              status == "active" || status == "grace",
              verifiedAt.timeIntervalSince1970 > 0, verifiedAt <= now,
              verifiedAt <= validUntil else { return .unknown }
        return validUntil > now ? .paid(validUntil: validUntil) : .free
    }
}

/// A verified transaction belonging to another explicit account is not
/// evidence of either payment or ambiguity for the current Firebase UID.
/// An absent token is different: it may be an unbound purchase and must
/// not be treated as a confirmed free account.
enum SubscriptionTransactionOwnership: Equatable {
    case current, foreign, unbound

    static func classify(transactionToken: UUID?, currentToken: UUID) -> Self {
        guard let transactionToken else { return .unbound }
        return transactionToken == currentToken ? .current : .foreign
    }

    static let foreignMessage = "購入は別の雀レートアカウントに紐付いています。契約したアカウントでログインしてください。"
}
