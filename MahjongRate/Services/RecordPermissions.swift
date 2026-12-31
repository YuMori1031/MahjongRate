//
//  RecordPermissions.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// ローカルの操作可否表示。実際の認可はRules/Callableが再検証する。
/// 購読状態には依存せず、認証確認済みUIDと所属・管理者・作成者だけで判定する。
enum RecordPermissions {
    static func canCreate(verifiedUID: String?) -> Bool {
        guard let verifiedUID else { return false }
        return !verifiedUID.isEmpty
    }

    static func isMember(verifiedUID: String?, memberIDs: [String]) -> Bool {
        guard canCreate(verifiedUID: verifiedUID), let verifiedUID else { return false }
        return memberIDs.contains(verifiedUID)
    }

    static func isOwner(verifiedUID: String?, owner: String?, memberIDs: [String]) -> Bool {
        isMember(verifiedUID: verifiedUID, memberIDs: memberIDs)
            && ResultAuthorPolicy.matchesRecordedAuthor(owner, uid: verifiedUID)
    }

    static func editResult(verifiedUID: String?, owner: String?, memberIDs: [String], resultAuthor: String?) -> Bool {
        isMember(verifiedUID: verifiedUID, memberIDs: memberIDs)
            && (isOwner(verifiedUID: verifiedUID, owner: owner, memberIDs: memberIDs)
                || ResultAuthorPolicy.matchesRecordedAuthor(resultAuthor, uid: verifiedUID))
    }

    static func editRound(verifiedUID: String?, owner: String?, memberIDs: [String], resultAuthor: String?, roundAuthor: String?) -> Bool {
        isMember(verifiedUID: verifiedUID, memberIDs: memberIDs)
            && (isOwner(verifiedUID: verifiedUID, owner: owner, memberIDs: memberIDs)
                || (ResultAuthorPolicy.matchesRecordedAuthor(resultAuthor, uid: verifiedUID)
                    && ResultAuthorPolicy.matchesRecordedAuthor(roundAuthor, uid: verifiedUID)))
    }

    static func notice(verifiedUID: String?, owner: String?, memberIDs: [String]) -> String {
        guard canCreate(verifiedUID: verifiedUID) else { return "ログインとメール認証の状態をご確認ください。" }
        guard isMember(verifiedUID: verifiedUID, memberIDs: memberIDs), let owner, !owner.isEmpty else {
            return "参加状況と管理者情報をご確認ください。"
        }
        return "この操作は記録の管理者に依頼してください。"
    }
}
