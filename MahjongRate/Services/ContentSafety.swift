//
//  ContentSafety.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 新規・変更された自由入力のみを検査する。既存記録を自動変更しない。
/// 露骨な脅迫・罵倒と不可視の制御文字に限定したローカルの補助検査。
/// 文脈やすべての不適切表現を判定できるものではない。
enum ContentSafety {
    static let supportURL = URL(string: "https://www.yumori.dev/support/#contact")!

    struct RejectedText: LocalizedError {
        var errorDescription: String? {
            "入力内容を確認してください。長すぎる文字列、制御文字、または不適切な表現は使用できません。"
        }
    }

    static func accepts(_ text: String, maxLength: Int = 200, allowEmpty: Bool = false) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (allowEmpty || !trimmed.isEmpty), text.unicodeScalars.count <= maxLength else { return false }
        guard !text.unicodeScalars.contains(where: { scalar in
            // 改行・タブは説明欄の通常入力として許容するが、文字方向を上書きする不可視文字は拒否。
            let value = scalar.value
            return (value < 32 && value != 9 && value != 10 && value != 13)
                || (127...159).contains(value)
                || (0x202A...0x202E).contains(value)
                || (0x2066...0x2069).contains(value)
                || value == 0x200B || value == 0xFEFF
        }) else { return false }
        let folded = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                     locale: Locale(identifier: "en_US_POSIX"))
        let compact = folded.components(separatedBy: .whitespacesAndNewlines).joined()
        let japanese = ["死ね", "殺すぞ", "自殺しろ", "首を吊れ", "消えろクズ"]
        if japanese.contains(where: compact.contains) { return false }
        let pattern = #"\b(kill\s+yourself|i\s+will\s+kill\s+you|fuck\s+you|go\s+die)\b"#
        return folded.range(of: pattern, options: .regularExpression) == nil
    }

    static func require(_ text: String, maxLength: Int = 200, allowEmpty: Bool = false) throws {
        guard accepts(text, maxLength: maxLength, allowEmpty: allowEmpty) else { throw RejectedText() }
    }

    static func safelyDisplayedName(_ text: String) -> String {
        accepts(text) ? text : "表示を制限したユーザー"
    }
}

/// 現在の端末・アカウントに限定したブロック。プロフィール表示を制限し、
/// グループの除名・申請拒否・履歴の保存とは独立させる。サーバー権限は変更しない。
enum LocalMemberBlockList {
    static let storageKey = "ugc.member-blocks.v1"

    private static func decode(_ data: Data) -> [String: [String]] {
        (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }

    static func members(in data: Data, owner: String?) -> Set<String> {
        guard let owner, !owner.isEmpty else { return [] }
        return Set(decode(data)[owner] ?? [])
    }

    static func toggle(_ target: String, owner: String?, in data: Data) -> Data {
        guard let owner, !owner.isEmpty, !target.isEmpty, target != owner else { return data }
        var all = decode(data)
        var blocked = Set(all[owner] ?? [])
        if blocked.contains(target) { blocked.remove(target) } else { blocked.insert(target) }
        all[owner] = blocked.isEmpty ? nil : blocked.sorted()
        return (try? JSONEncoder().encode(all)) ?? data
    }

    static func clear(owner: String?, in data: Data) -> Data {
        guard let owner else { return data }
        var all = decode(data)
        all.removeValue(forKey: owner)
        return (try? JSONEncoder().encode(all)) ?? data
    }
}
