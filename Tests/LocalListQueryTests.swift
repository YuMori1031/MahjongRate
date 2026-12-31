//
//  LocalListQueryTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main
struct LocalListQueryTests {
    private struct Item {
        let id: String
        let title: String
        let date: Date
        let details: [String]
    }

    static func main() {
        var count = 0
        func check(_ condition: Bool, _ note: String) {
            precondition(condition, "FAIL \(note)")
            count += 1
        }
        func search(_ query: String, _ fields: [String]) -> Bool {
            LocalListQuery.matches(terms: LocalListQuery.terms(for: query), fields: fields)
        }
        let tz = TimeZone(identifier: "Asia/Tokyo")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d))!
        }

        let feb = date(2026, 2, 3), nov = date(2026, 11, 9)
        let fields = ["自宅麻雀", "Café 赤ドラ 半荘", "管理者", "参加者 ４人"]
            + LocalListQuery.dateFields(for: feb, timeZone: tz)
        check(search("", fields), "empty restores all")
        check(search(" 　 \n\t", fields), "whitespace restores all")
        check(search("自宅", fields), "partial title")
        check(search("ｃＡＦＥ", fields), "case/width/diacritic")
        check(search("自宅  赤ドラ", fields), "all terms across fields")
        check(!search("自宅 東風", fields), "all terms must match")
        check(search("管理者", fields), "visible role metadata")
        check(search("４人", fields), "width-insensitive number")
        check(search("2026年2月3日", fields), "Japanese date")
        check(search("2026年02月03日", fields), "padded Japanese date")
        check(search("2026年2月", fields), "Japanese month")
        check(search("２０２６／０２／０３", fields), "width-insensitive date")
        check(search("2026-02-03", fields), "ISO date")
        check(search("2026/2/3", fields), "unpadded date")
        check(!search("2026/2/4", fields), "wrong date")
        check(!search("UID-hidden", fields), "internal identifiers not in fields")
        check(search("佐藤 半荘", ["半荘", "佐藤"]), "known player names")
        check(search("タイトルなし", ["タイトルなし"]), "legacy blank display title")
        check(LocalListQuery.monthKey(for: feb, timeZone: tz) == "2026年02月", "February group")
        check(LocalListQuery.monthKey(for: nov, timeZone: tz) == "2026年11月", "November group")
        let boundary = ISO8601DateFormatter().date(from: "2026-01-31T15:30:00Z")!
        check(LocalListQuery.monthKey(for: boundary, timeZone: tz) == "2026年02月", "local month boundary")
        check(LocalListQuery.monthKey(for: boundary, timeZone: TimeZone(secondsFromGMT: 0)!) == "2026年01月", "UTC month boundary")
        let items = [
            Item(id: "a", title: "Team 10", date: feb, details: ["自宅"]),
            Item(id: "b", title: "Team 2", date: nov, details: ["半荘"]),
            Item(id: "c", title: "Team 2", date: nov, details: ["赤ドラ"]),
            Item(id: "d", title: "Alpha", date: date(2025, 12, 31), details: ["山田"])
        ]
        func ids(_ order: LocalListSortOrder, in rows: [Item] = items) -> [String] {
            LocalListQuery.ordered(rows, by: order, date: { $0.date }, title: { $0.title }).map(\.id)
        }
        check(ids(.newestFirst) == ["b", "c", "a", "d"], "default date descending and stable ties")
        check(ids(.oldestFirst) == ["d", "a", "b", "c"], "ascending date stable ties")
        check(ids(.titleAscending) == ["d", "b", "c", "a"], "natural numeric global title ascending")
        check(ids(.titleDescending) == ["a", "b", "c", "d"], "natural numeric global title descending")
        let filtered = items.filter { search("team 2", [$0.title] + $0.details) }
        check(ids(.newestFirst, in: filtered) == ["b", "c"], "search then sort preserves source identity")
        check(items.count == 4, "original count unaffected")
        check(items.filter { search("not found", [$0.title]) }.isEmpty, "zero matches distinguishable from 4 originals")
        check(LocalListSortOrder.newestFirst.groupsByMonth && LocalListSortOrder.oldestFirst.groupsByMonth, "chronological month grouping")
        check(!LocalListSortOrder.titleAscending.groupsByMonth && !LocalListSortOrder.titleDescending.groupsByMonth, "titles globally ordered")

        check(!LocalListQuery.blocksAdvertising(searchPresented: false, query: "", sortPresented: false), "idle allows ad policy to decide")
        check(LocalListQuery.blocksAdvertising(searchPresented: true, query: "", sortPresented: false), "focused empty search suppresses")
        check(LocalListQuery.blocksAdvertising(searchPresented: false, query: "A", sortPresented: false), "nonempty dismissed search suppresses")
        check(LocalListQuery.blocksAdvertising(searchPresented: false, query: " ", sortPresented: false), "whitespace field suppresses")
        check(LocalListQuery.blocksAdvertising(searchPresented: false, query: "", sortPresented: true), "sort menu suppresses")

        var scope = GameResultObservationScope()
        check(!scope.isCurrent(recordID: "A", uid: "U1"), "empty scope denies")
        let first = scope.begin(recordID: "A", uid: "U1")
        check(scope.accepts(recordID: "A", uid: "U1", generation: first), "current snapshot accepted")
        check(!scope.accepts(recordID: "B", uid: "U1", generation: first), "other record denied")
        check(!scope.accepts(recordID: "A", uid: "U2", generation: first), "other account denied")
        let retry = scope.begin(recordID: "A", uid: "U1")
        check(!scope.accepts(recordID: "A", uid: "U1", generation: first), "stale same-record retry rejected")
        check(scope.accepts(recordID: "A", uid: "U1", generation: retry), "new retry accepted")
        let second = scope.begin(recordID: "B", uid: "U1")
        check(!scope.accepts(recordID: "A", uid: "U1", generation: retry), "late previous record rejected")
        check(scope.accepts(recordID: "B", uid: "U1", generation: second), "new current record accepted")
        let switched = scope.begin(recordID: "B", uid: "U2")
        check(!scope.accepts(recordID: "B", uid: "U1", generation: second), "late previous session rejected")
        check(scope.accepts(recordID: "B", uid: "U2", generation: switched), "new session accepted")
        scope.reset()
        check(!scope.accepts(recordID: "B", uid: "U2", generation: switched), "logout reset rejects delayed callback")
        print("PASS: \(count) local search, sort, ad suppression and result observation scope assertions")
    }
}
