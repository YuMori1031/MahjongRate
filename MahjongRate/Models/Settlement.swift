import Foundation

/// 対局結果ごとに保存する。設定のない既存データは従来の合算方式を使う。
struct SettlementRule: Codable, Equatable {
    var returnPoints: Int
    var uma = [0, 0, 0, 0]

    var seats: Int { uma.count }
    var isValid: Bool {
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

extension GameResult {
    /// 戦ごとの精算は百点単位の端数を残す。未到着のスコアを0点とみなして順位を決めない。
    func settlement(_ scores: [Score]) -> [String: SettlementLine]? {
        guard let rule = settlementRule, rule.isValid else { return nil }
        let active = scores.filter { !$0.isResting && playerIDs.contains($0.playerID) }
        guard active.count == rule.seats,
              Set(active.map(\.playerID)).count == rule.seats,
              active.reduce(Decimal.zero, { $0 + Decimal($1.points) * 100 }) == Decimal(basePoints) * Decimal(rule.seats)
        else { return nil }

        var lines: [String: SettlementLine] = [:]
        for score in active {
            let ahead = active.filter { $0.points > score.points }.count
            let tied = active.filter { $0.points == score.points }.count
            // 同点者が占める全順位のウマを分配し、同点首位ならオカも分配する。
            let uma = Double(rule.uma[ahead..<(ahead + tied)].reduce(0, +)) / Double(tied)
            let oka = ahead == 0 ? rule.oka(base: basePoints) / Double(tied) : 0
            let raw = (Double(score.points) - Double(rule.returnPoints) / 100) / 10
            lines[score.playerID] = SettlementLine(rank: ahead + 1, raw: raw, uma: uma, oka: oka,
                                                     balance: (raw + uma + oka) * rate)
        }
        return lines
    }

    /// 詳細と統計で同じ戦を同じ方法で精算する。従来方式だけは合算後に丸める。
    func balances(for rounds: [[Score]]) -> [String: Double] {
        var totals: [String: Double] = [:]
        if settlementRule == nil {
            let played = rounds.flatMap { $0 }.filter { !$0.isResting && playerIDs.contains($0.playerID) }
            return Dictionary(grouping: played, by: \.playerID).mapValues { balance(for: $0) }
        }
        for round in rounds {
            guard let lines = settlement(round) else { continue }
            for (id, line) in lines { totals[id, default: 0] += line.balance }
        }
        return totals
    }
}
