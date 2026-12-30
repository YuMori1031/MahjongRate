//
//  SubscriptionPermissions.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// アドバイザリ表示のみ。Rules/Callable側の認可を代替しない。
enum SubscriptionPermissions {
    static func paidOwner(uid: String?, owner: String?, state: SubscriptionAccessState) -> Bool {
        ResultAuthorPolicy.matchesRecordedAuthor(owner, uid: uid) && state.isPaid()
    }
    static func editResult(uid: String?, owner: String?, resultAuthor: String?, state: SubscriptionAccessState) -> Bool {
        paidOwner(uid: uid, owner: owner, state: state) || ResultAuthorPolicy.matchesRecordedAuthor(resultAuthor, uid: uid)
    }
    static func editRound(uid: String?, owner: String?, resultAuthor: String?, roundAuthor: String?, state: SubscriptionAccessState) -> Bool {
        paidOwner(uid: uid, owner: owner, state: state) ||
            (ResultAuthorPolicy.matchesRecordedAuthor(resultAuthor, uid: uid) && ResultAuthorPolicy.matchesRecordedAuthor(roundAuthor, uid: uid))
    }
    static func notice(uid: String?, owner: String?, state: SubscriptionAccessState) -> String {
        if let owner, owner != uid { return "この操作は有料プランのグループ管理者に依頼してください。" }
        if state == .unknown { return "契約状態を確認できません。通信状況を確認し、管理者プランで再確認してください。" }
        return "この操作には有料の管理者プランが必要です。"
    }
}
