//
//  ResultAuthorPolicy.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// ローカル表示・作成時の再送照合用。権限を付与する判断ではなく、
/// 実際の認可はサーバーの認証・所属・管理者・作成者・Security Rules が行う。
enum ResultAuthorPolicy {
    static func matchesRecordedAuthor(_ recorded: String?, uid: String?) -> Bool {
        guard let recorded, !recorded.isEmpty, let uid, !uid.isEmpty else { return false }
        return recorded == uid
    }
}
