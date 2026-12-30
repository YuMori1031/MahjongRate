//
//  SubscriptionDisplayPolicyTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main struct SubscriptionDisplayPolicyTests {
    static func main() {
        var count = 0
        func check(_ test: @autoclosure () -> Bool) { precondition(test()); count += 1 }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let past = now.addingTimeInterval(-10)
        let future = now.addingTimeInterval(100)
        func row(version: Int = 1, uid: String = "A", status: String = "active", verifiedAt: Date = past, until: Date = future) -> SubscriptionAccessState {
            SubscriptionEntitlementRow(schemaVersion: version, uid: uid, status: status, validUntil: until, verifiedAt: verifiedAt).displayState(for: "A", at: now)
        }
        check(!SubscriptionAccessState.unknown.mayShowAds)
        check(SubscriptionAccessState.free.mayShowAds)
        check(!row().mayShowAds)
        check(row().isPaid(at: now))
        check(!row().isPaid(at: future))
        check(row(status: "grace").isPaid(at: now))
        check(row(until: now) == .free)
        check(row(until: past) == .free)
        check(row(status: "expired") == .unknown)
        check(row(uid: "B") == .unknown)
        check(row(version: 2) == .unknown)
        check(row(verifiedAt: future) == .unknown)
        check(row(verifiedAt: Date(timeIntervalSince1970: 0)) == .unknown)
        check(!ResultAuthorPolicy.matchesRecordedAuthor(nil, uid: "A"))
        check(!ResultAuthorPolicy.matchesRecordedAuthor("", uid: ""))
        check(!ResultAuthorPolicy.matchesRecordedAuthor("B", uid: "A"))
        check(!ResultAuthorPolicy.matchesRecordedAuthor("A", uid: nil))
        check(ResultAuthorPolicy.matchesRecordedAuthor("A", uid: "A"))
        print("PASS \(count) subscription display + author policy assertions")
    }
}
