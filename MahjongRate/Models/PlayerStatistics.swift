import Foundation

struct PlayerStatistics: Identifiable {
    struct Entry: Identifiable {
        let id: Int
        let title: String
        let balance: Double
    }

    let id: String
    let name: String
    var history: [Entry] = []
    var ranks: [Int: Int] = [:]
    var total: Double { history.last?.balance ?? 0 }
    var count: Int { ranks.values.reduce(0, +) }
    var average: Double {
        Double(ranks.reduce(0) { $0 + $1.key * $1.value }) / Double(max(count, 1))
    }
    var firstRate: Double { Double(ranks[1, default: 0]) / Double(max(count, 1)) }

    /// 休みを除き、同点なら同順位として対局結果を加算する。
    static func append(_ result: GameResult, rounds: [[Score]], names: [String: String],
                       to stats: inout [String: PlayerStatistics]) {
        let participants = Set(result.playerIDs)
        var played: [String: [Score]] = [:]
        for round in rounds {
            let active = round.filter { !$0.isResting && participants.contains($0.playerID) }
            for score in active {
                let id = score.playerID
                let rank = 1 + active.filter { $0.points > score.points }.count
                let player = PlayerStatistics(id: id, name: names[id] ?? "未登録（" + id.prefix(4) + "）")
                stats[id, default: player].ranks[rank, default: 0] += 1
                played[id, default: []].append(score)
            }
        }
        for (id, scores) in played {
            guard var player = stats[id] else { continue }
            let amount = player.total + result.balance(for: scores)
            player.history.append(Entry(id: player.history.count + 1, title: result.title, balance: amount))
            stats[id] = player
        }
    }
}
