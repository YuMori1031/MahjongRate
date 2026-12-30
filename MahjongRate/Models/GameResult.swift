//
//  GameResult.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import Foundation
import FirebaseFirestore

/// 対局セッションの結果情報を表すデータモデル
struct GameResult: Identifiable, Codable {
    /// FirestoreのドキュメントID
    @DocumentID var id: String?
    /// 親となる対局記録ID
    var gameRecordID: String
    /// 作成者UID。旧レコードでは欠落可能、作成後の変更は許可しない。
    let createdBy: String?
    /// 対局日
    var date: Date
    /// セッション名
    var title: String
    /// レート
    var rate: Double
    /// 原点
    var basePoints: Int
    var settlementRule: SettlementRule?
    /// 参加プレイヤーID一覧
    var playerIDs: [String] = []
    /// 更新日時
    var updatedAt: Timestamp?

    /// 対局結果を生成する
    init(
        id: String? = nil,
        gameRecordID: String,
        date: Date,
        title: String,
        rate: Double,
        basePoints: Int,
        settlementRule: SettlementRule? = nil,
        playerIDs: [String] = [],
        updatedAt: Timestamp? = nil,
        createdBy: String? = nil
    ) {
        self.id = id
        self.gameRecordID = gameRecordID
        self.createdBy = createdBy
        self.date = date
        self.title = title
        self.rate = rate
        self.basePoints = basePoints
        self.settlementRule = settlementRule
        self.playerIDs = playerIDs
        self.updatedAt = updatedAt
    }
}

extension GameResult {
    /// UIの候補値より十分広い、旧データを考慮した安全な数値範囲。
    static let maximumRate = 1_000_000.0
    static let maximumBasePoints = 1_000_000
    static let maximumScore = Int.max / 100

    static func validPlayerIDs(_ ids: [String]) -> Bool {
        !ids.isEmpty && ids.count <= 10 && Set(ids).count == ids.count &&
            ids.allSatisfy { !$0.isEmpty && !$0.contains("/") }
    }

    var hasValidCalculationSettings: Bool {
        rate.isFinite && (0...Self.maximumRate).contains(rate) &&
            (0...Self.maximumBasePoints).contains(basePoints) &&
            Self.validPlayerIDs(playerIDs) && (settlementRule?.isValid ?? true)
    }

    /// Intへの危険な変換をしない。旧来の小数レートも表示する。
    var rateDisplay: String {
        rate.isFinite && (0...Self.maximumRate).contains(rate) ? rate.formatted() : "不正な値"
    }

    /// 対局詳細と統計で収支を一致させるため、両画面でこの計算を使う。
    /// 1人分の参加局だけを渡す。保存値は百点単位、基準点は1局あたりの実点数。
    /// 対局ごとに合計点を千点単位に丸めてから収支を計算する。
    func balance(for playedScores: [Score]) -> Double? {
        guard hasValidCalculationSettings,
              playedScores.allSatisfy({ !$0.isResting && $0.points.magnitude <= UInt(Self.maximumScore) }) else { return nil }
        // 1局ごとの点数がIntに収まっても、合算や切り上げで上限を超えるため、計算前にDecimalへ変換する。
        let hundreds = playedScores.reduce(Decimal.zero) { $0 + Decimal($1.points) }
        var thousands = hundreds / 10
        var rounded = Decimal.zero
        // 従来どおり、正の合計は四捨五入し、負の合計はゼロ方向に丸める（−1,600点 → −1,000点）。
        NSDecimalRound(&rounded, &thousands, 0, hundreds < 0 ? .up : .plain)
        let difference = rounded * 1000 - Decimal(basePoints) * Decimal(playedScores.count)
        let value = NSDecimalNumber(decimal: difference).doubleValue * (rate / 1000)
        return value.isFinite ? value : nil
    }
}
