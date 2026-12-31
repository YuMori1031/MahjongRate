//
//  LocalListQuery.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 表示順の選択肢。既存の時系列（新しい順）を既定とする。
enum LocalListSortOrder: CaseIterable, Hashable {
    case newestFirst, oldestFirst, titleAscending, titleDescending

    var label: String {
        switch self {
        case .newestFirst: return "新しい順"
        case .oldestFirst: return "古い順"
        case .titleAscending: return "タイトル昇順"
        case .titleDescending: return "タイトル降順"
        }
    }

    /// 時系列だけ月別セクションにし、タイトル順は一覧全体で並べる。
    var groupsByMonth: Bool {
        self == .newestFirst || self == .oldestFirst
    }
}

/// 取得済みの表示データだけを検索し、通信・保存・所属判定には影響させない。
enum LocalListQuery {
    private static let locale = Locale(identifier: "ja_JP")

    /// フォーカス中・検索対象を絞り込み中・並べ替え選択中は広告が操作を遮らない。
    static func blocksAdvertising(searchPresented: Bool, query: String, sortPresented: Bool) -> Bool {
        searchPresented || !query.isEmpty || sortPresented
    }

    static func terms(for query: String) -> [String] {
        normalized(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
            .precomposedStringWithCanonicalMapping
    }

    static func matches(terms: [String], fields: [String]) -> Bool {
        guard !terms.isEmpty else { return true }
        let normalizedFields = fields.map(normalized)
        return terms.allSatisfy { term in
            normalizedFields.contains { $0.contains(term) }
        }
    }

    /// 日本語表示とよく使う年月・日付表記で検索できるようにする。
    /// タイムゾーンは一覧の表示時刻に合わせる。
    static func dateFields(for date: Date, timeZone: TimeZone = .current) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = components.year, let m = components.month, let d = components.day else { return [] }
        let mm = String(format: "%02d", m)
        let dd = String(format: "%02d", d)
        return ["\(y)年\(m)月\(d)日", "\(y)年\(mm)月\(dd)日",
                "\(y)年\(m)月", "\(y)年\(mm)月",
                "\(y)/\(m)/\(d)", "\(y)/\(mm)/\(dd)",
                "\(y)-\(m)-\(d)", "\(y)-\(mm)-\(dd)",
                "\(y)/\(m)", "\(y)/\(mm)", "\(y)-\(m)", "\(y)-\(mm)"]
    }

    static func monthKey(for date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month], from: date)
        guard let y = c.year, let m = c.month else { return "" }
        return String(format: "%04d年%02d月", y, m)
    }

    /// 同一日時・同一タイトルでは取得済み配列内の順番を維持して表示の揺れを防ぐ。
    static func ordered<Item>(_ items: [Item], by order: LocalListSortOrder,
                              date: (Item) -> Date, title: (Item) -> String) -> [Item] {
        items.enumerated().sorted { lhs, rhs in
            switch order {
            case .newestFirst, .oldestFirst:
                let left = date(lhs.element)
                let right = date(rhs.element)
                if left != right {
                    return order == .newestFirst ? left > right : left < right
                }
            case .titleAscending, .titleDescending:
                let comparison = title(lhs.element).compare(title(rhs.element),
                    options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive, .numeric], locale: locale)
                if comparison != .orderedSame {
                    return order == .titleAscending ? comparison == .orderedAscending : comparison == .orderedDescending
                }
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
