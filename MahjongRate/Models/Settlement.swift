import Foundation

/// 対局結果ごとに保存する。設定のない既存データは従来の合算方式を使う。
struct SettlementRule: Codable, Equatable {
    var returnPoints: Int
    var uma = [0, 0, 0, 0]

    var seats: Int { uma.count }
    var isValid: Bool {
        (0...GameResult.maximumBasePoints).contains(returnPoints) &&
            (3...4).contains(seats) && uma.allSatisfy { (-100...100).contains($0) }
            && uma.reduce(0, +) == 0
    }

    func oka(base: Int) -> Double {
        (Double(returnPoints) - Double(base)) * Double(seats) / 1000
    }

    var description: String {
        uma.allSatisfy { $0 == 0 } ? "なし" : uma.map { $0 > 0 ? "+\($0)" : String($0) }.joined(separator: " / ")
    }
}

/// 編集中は値を保持し、画面の更新中に入力欄の参照先が消えないようにする。
struct SettlementDraft {
    var values: SettlementRule
    private let preservePerGame: Bool

    init(base: Int, existing: SettlementRule? = nil) {
        values = existing ?? SettlementRule(returnPoints: base)
        // 旧版ではウマ・オカなしでも各戦精算を選べた。編集だけで丸め方を変えない。
        preservePerGame = existing != nil && values.returnPoints == base && values.uma.allSatisfy { $0 == 0 }
    }

    func savedRule(base: Int) -> SettlementRule? {
        let hasBonus = values.returnPoints != base || values.uma.contains { $0 != 0 }
        return preservePerGame || hasBonus ? values : nil
    }
}

struct SettlementLine {
    let rank: Int
    let raw: Double
    let uma: Double
    let oka: Double
    let balance: Double
}

/// 1局の保存値と、保存当時に期待していた参加ID。未取得は空配列として除外する。
struct RoundScoreSnapshot {
    var expectedPlayerIDs: [String]? = nil
    var roundID: String? = nil
    let scores: [Score]
}

extension GameResult {
    /// 休みを含む全員分の保存文書が、一意かつ期待したIDに対応することを確認する。
    /// 旧方式は参加人数・総点のルールが設定されていないので、正当な少人数対局は維持する。
    func validatedActiveScores(for round: RoundScoreSnapshot) -> [Score]? {
        let expected = round.expectedPlayerIDs ?? playerIDs
        guard hasValidCalculationSettings, Self.validPlayerIDs(expected),
              Set(expected).isSubset(of: Set(playerIDs)),
              round.scores.count == expected.count,
              Set(round.scores.map(\.playerID)) == Set(expected),
              round.scores.allSatisfy({ score in
                  score.gameRecordID == gameRecordID &&
                  (id == nil || score.gameResultID == id) &&
                  (round.roundID == nil || score.gameRoundID == round.roundID) &&
                  score.points.magnitude <= UInt(Self.maximumScore) &&
                  (!score.isResting || score.points == 0)
              }) else { return nil }

        let active = round.scores.filter { !$0.isResting }
        if let rule = settlementRule {
            guard active.count == rule.seats,
                  active.reduce(Decimal.zero, { $0 + Decimal($1.points) * 100 }) == Decimal(basePoints) * Decimal(rule.seats)
            else { return nil }
        }
        return active
    }

    /// 戦ごとの精算は百点単位の端数を残す。未到着のスコアを0点とみなして順位を決めない。
    func settlement(_ scores: [Score]) -> [String: SettlementLine]? {
        settlement(RoundScoreSnapshot(scores: scores))
    }

    func settlement(_ round: RoundScoreSnapshot) -> [String: SettlementLine]? {
        guard let rule = settlementRule, let active = validatedActiveScores(for: round) else { return nil }
        var lines: [String: SettlementLine] = [:]
        for score in active {
            let ahead = active.filter { $0.points > score.points }.count
            let tied = active.filter { $0.points == score.points }.count
            let uma = Double(rule.uma[ahead..<(ahead + tied)].reduce(0, +)) / Double(tied)
            let oka = ahead == 0 ? rule.oka(base: basePoints) / Double(tied) : 0
            let raw = (Double(score.points) - Double(rule.returnPoints) / 100) / 10
            let balance = (raw + uma + oka) * rate
            guard balance.isFinite else { return nil }
            lines[score.playerID] = SettlementLine(rank: ahead + 1, raw: raw, uma: uma, oka: oka, balance: balance)
        }
        return lines
    }

    /// 呼び出し元に歴史的な局の期待IDがない場合も旧データの仕様を保つ。
    func balances(for rounds: [[Score]]) -> [String: Double] {
        balances(for: rounds.map { RoundScoreSnapshot(scores: $0) })
    }

    /// 詳細と統計で同じ戦を同じ方法で精算する。従来方式だけは合算後に丸める。
    func balances(for rounds: [RoundScoreSnapshot]) -> [String: Double] {
        if settlementRule == nil {
            let played = rounds.compactMap { validatedActiveScores(for: $0) }.flatMap { $0 }
            return Dictionary(grouping: played, by: \.playerID).compactMapValues { balance(for: $0) }
        }
        var totals: [String: Double] = [:]
        for round in rounds {
            guard let lines = settlement(round) else { continue }
            for (id, line) in lines {
                let value = totals[id, default: 0] + line.balance
                if value.isFinite { totals[id] = value }
            }
        }
        return totals
    }
}
