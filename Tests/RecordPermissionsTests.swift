//
//  RecordPermissionsTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main
struct RecordPermissionsTests {
    static func main() {
        var count = 0
        func check(_ actual: Bool, _ expected: Bool = true, _ label: String) {
            precondition(actual == expected, "FAIL: \(label)")
            count += 1
        }

        let members = ["A", "B", "C"]
        let now = Date()
        let accessStates: [SubscriptionAccessState] = [
            .free, .unknown, .paid(validUntil: now.addingTimeInterval(3600)),
            .paid(validUntil: now.addingTimeInterval(-3600))
        ]
        // 操作権限のAPIに購読状態を渡す引数自体がない。
        // どの広告状態でも同一の管理者/参加者/作成者マトリクスで判定できる。
        for state in accessStates {
            check(RecordPermissions.canCreate(verifiedUID: "B"), true, "create group \(state)")
            check(RecordPermissions.isOwner(verifiedUID: "A", owner: "A", memberIDs: members), true, "owner \(state)")
            check(RecordPermissions.isOwner(verifiedUID: "B", owner: "A", memberIDs: members), false, "participant cannot manage \(state)")
            check(RecordPermissions.isMember(verifiedUID: "B", memberIDs: members), true, "participant may add result \(state)")
            check(RecordPermissions.editResult(verifiedUID: "B", owner: "A", memberIDs: members, resultAuthor: "B"), true, "author edits result \(state)")
            check(RecordPermissions.editResult(verifiedUID: "B", owner: "A", memberIDs: members, resultAuthor: "C"), false, "participant cannot edit another result \(state)")
            check(RecordPermissions.editResult(verifiedUID: "A", owner: "A", memberIDs: members, resultAuthor: nil), true, "owner edits legacy result \(state)")
            check(RecordPermissions.editResult(verifiedUID: "B", owner: "A", memberIDs: members, resultAuthor: nil), false, "participant cannot edit legacy result \(state)")
            check(RecordPermissions.editRound(verifiedUID: "B", owner: "A", memberIDs: members, resultAuthor: "B", roundAuthor: "B"), true, "author edits own round \(state)")
            check(RecordPermissions.editRound(verifiedUID: "B", owner: "A", memberIDs: members, resultAuthor: "B", roundAuthor: "C"), false, "participant cannot edit other round \(state)")
            check(RecordPermissions.editRound(verifiedUID: "B", owner: "A", memberIDs: members, resultAuthor: "C", roundAuthor: "B"), false, "participant cannot edit another result round \(state)")
            check(RecordPermissions.editRound(verifiedUID: "A", owner: "A", memberIDs: members, resultAuthor: nil, roundAuthor: nil), true, "owner edits legacy round \(state)")
            check(state.mayShowAds, state == .free, "only confirmed free can show ads")
        }
        check(RecordPermissions.canCreate(verifiedUID: nil), false, "unauthenticated/unverified cannot create")
        check(RecordPermissions.canCreate(verifiedUID: ""), false, "empty UID cannot create")
        check(RecordPermissions.isMember(verifiedUID: nil, memberIDs: [""]), false, "nil UID cannot join")
        check(RecordPermissions.isMember(verifiedUID: "", memberIDs: [""]), false, "empty UID cannot join")
        check(RecordPermissions.isMember(verifiedUID: "D", memberIDs: members), false, "outsider cannot add")
        check(RecordPermissions.isOwner(verifiedUID: "D", owner: "D", memberIDs: members), false, "stale owner outside group cannot manage")
        check(RecordPermissions.isOwner(verifiedUID: "A", owner: nil, memberIDs: members), false, "missing owner is denied")
        check(RecordPermissions.isOwner(verifiedUID: "A", owner: "A", memberIDs: []), false, "missing group state is denied")
        check(RecordPermissions.editResult(verifiedUID: "D", owner: "A", memberIDs: members, resultAuthor: "D"), false, "former member author denied")
        check(RecordPermissions.editRound(verifiedUID: "D", owner: "A", memberIDs: members, resultAuthor: "D", roundAuthor: "D"), false, "former member round denied")
        check(RecordPermissions.editResult(verifiedUID: nil, owner: nil, memberIDs: members, resultAuthor: nil), false, "nil matching nil never grants")
        check(RecordPermissions.editRound(verifiedUID: "B", owner: "A", memberIDs: members, resultAuthor: "B", roundAuthor: nil), false, "participant cannot edit legacy round")
        check(RecordPermissions.isOwner(verifiedUID: "A", owner: "B", memberIDs: members), false, "former owner after transfer denied")
        check(RecordPermissions.isOwner(verifiedUID: "B", owner: "B", memberIDs: members), true, "successor owner after transfer allowed")
        check(RecordPermissions.notice(verifiedUID: "B", owner: "A", memberIDs: members).contains("管理者"), true, "role notice")
        check(RecordPermissions.notice(verifiedUID: nil, owner: "A", memberIDs: members).contains("メール認証"), true, "auth notice")
        check(RecordPermissions.notice(verifiedUID: "D", owner: "A", memberIDs: members).contains("参加状況"), true, "membership notice")
        print("PASS: \(count) role, author, ad-state, and fail-closed assertions")
    }
}
