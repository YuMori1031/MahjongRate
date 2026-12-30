import Foundation

/// 記録内の成績をプレイヤーIDごとに集計する。順位は局単位、収支は対局結果単位で扱う。
struct PlayerStatistics: Identifiable {
    /// 本人が参加した対局に限り、参加順の連番とその対局終了時点の累計収支を保持する。
    struct Entry: Identifiable {
        let id: Int
        let title: String
        let balance: Double
    }

    let id: String
    let name: String
    var history: [Entry] = []
    /// 順位ごとの獲得局数。平均順位とトップ率の分母には休みを含めない。
    var ranks: [Int: Int] = [:]
    var total: Double { history.last?.balance ?? 0 }
    var count: Int { ranks.values.reduce(0, +) }
    var average: Double {
        Double(ranks.reduce(0) { $0 + $1.key * $1.value }) / Double(max(count, 1))
    }
    var firstRate: Double { Double(ranks[1, default: 0]) / Double(max(count, 1)) }

    /// 休みを除き、同点なら同順位として対局結果を加算する。
    /// 返り値は、人数や合計点が合わず精算から除外した戦数。
    @discardableResult
    static func append(_ result: GameResult, rounds: [[Score]], names: [String: String],
                       to stats: inout [String: PlayerStatistics]) -> Int {
        append(result, rounds: rounds.map { RoundScoreSnapshot(scores: $0) }, names: names, to: &stats)
    }

    @discardableResult
    static func append(_ result: GameResult, rounds: [RoundScoreSnapshot], names: [String: String],
                       to stats: inout [String: PlayerStatistics]) -> Int {
        var excluded = 0
        let balances = result.balances(for: rounds)
        for round in rounds {
            guard let active = result.validatedActiveScores(for: round) else {
                excluded += 1
                continue
            }
            for score in active {
                let id = score.playerID
                // 自分より高得点の人数だけを数える。同点首位が2人なら、次の人は3位になる。
                let rank = 1 + active.filter { $0.points > score.points }.count
                let player = PlayerStatistics(id: id, name: names[id] ?? "未登録（" + id.prefix(4) + "）")
                stats[id, default: player].ranks[rank, default: 0] += 1
            }
        }
        // 横軸は本人の参加順なので、全局休みの対局は履歴に加えない。
        for (id, balance) in balances {
            guard var player = stats[id] else { continue }
            let amount = player.total + balance
            guard amount.isFinite else { continue }
            player.history.append(Entry(id: player.history.count + 1, title: result.title, balance: amount))
            stats[id] = player
        }
        return excluded
    }
}
