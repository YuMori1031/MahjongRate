//
//  SubscriptionPermissionsTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main struct SubscriptionPermissionsTests {
    static func main() {
        let paid = SubscriptionAccessState.paid(validUntil: Date().addingTimeInterval(3600))
        let expired = SubscriptionAccessState.paid(validUntil: Date().addingTimeInterval(-1))
        var checks = 0
        func check(_ test: @autoclosure () -> Bool) { precondition(test()); checks += 1 }
        check(SubscriptionPermissions.paidOwner(uid: "A", owner: "A", state: paid))
        check(!SubscriptionPermissions.paidOwner(uid: "A", owner: "B", state: paid))
        check(!SubscriptionPermissions.paidOwner(uid: "A", owner: "A", state: .free))
        check(!SubscriptionPermissions.paidOwner(uid: "A", owner: "A", state: .unknown))
        check(!SubscriptionPermissions.paidOwner(uid: "A", owner: "A", state: expired))
        check(SubscriptionPermissions.editResult(uid: "A", owner: "B", resultAuthor: "A", state: .free))
        check(!SubscriptionPermissions.editResult(uid: "A", owner: "B", resultAuthor: "B", state: paid))
        check(!SubscriptionPermissions.editResult(uid: "A", owner: "A", resultAuthor: nil, state: .free))
        check(SubscriptionPermissions.editResult(uid: "A", owner: "A", resultAuthor: nil, state: paid))
        check(SubscriptionPermissions.editRound(uid: "A", owner: "B", resultAuthor: "A", roundAuthor: "A", state: .free))
        check(!SubscriptionPermissions.editRound(uid: "A", owner: "B", resultAuthor: "A", roundAuthor: "B", state: .free))
        check(!SubscriptionPermissions.editRound(uid: "A", owner: "B", resultAuthor: "B", roundAuthor: "A", state: .free))
        check(!SubscriptionPermissions.editRound(uid: "A", owner: "B", resultAuthor: "A", roundAuthor: nil, state: .free))
        check(SubscriptionPermissions.editRound(uid: "A", owner: "A", resultAuthor: nil, roundAuthor: nil, state: paid))
        check(!SubscriptionPermissions.editResult(uid: nil, owner: nil, resultAuthor: nil, state: paid))
        check(SubscriptionPermissions.notice(uid: "A", owner: "B", state: paid).contains("依頼"))
        check(SubscriptionPermissions.notice(uid: "A", owner: "A", state: .unknown).contains("確認"))
        print("PASS \(checks) subscription permissions assertions")
    }
}
