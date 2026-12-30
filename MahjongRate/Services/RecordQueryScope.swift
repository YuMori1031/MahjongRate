//
//  RecordQueryScope.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import CoreFoundation

/// IDトークン上のサーバー設定クレームによる一覧検索範囲。
/// 数値1や文字列"true"等をBooleanのtrueとして解釈しない。
enum RecordQueryScope: Equatable, Sendable {
    case normal
    case reviewQA

    /// Same app UI; scope is chosen from signed Firebase claims only.
    /// Firestore Rules independently enforce the server-owned marker.
    var subscriptionEntitlementsCollection: String {
        switch self {
        case .normal: return "subscriptionEntitlements"
        case .reviewQA: return "reviewSubscriptionEntitlements"
        }
    }

    enum ClaimError: Error {
        case invalidReviewQAClaim
    }

    init(claims: [String: Any]) throws {
        guard let raw = claims["reviewQA"] else {
            self = .normal
            return
        }
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw ClaimError.invalidReviewQAClaim
        }
        self = number.boolValue ? .reviewQA : .normal
    }
}
