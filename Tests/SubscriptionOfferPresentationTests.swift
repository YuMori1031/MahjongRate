//
//  SubscriptionOfferPresentationTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main struct SubscriptionOfferPresentationTests {
    static func main() {
        typealias P = SubscriptionOfferPresentation
        var n = 0
        func check(_ condition: @autoclosure () -> Bool) { precondition(condition()); n += 1 }
        check(P.duration(value: 1, unit: .month) == "1か月")
        check(P.duration(value: 1, unit: .year) == "1年")
        check(P.duration(value: 7, unit: .day) == "7日")
        check(P.duration(value: 1, unit: .week, count: 2) == "2週間")
        check(P.duration(value: 0, unit: .day) == nil)
        check(P.duration(value: 1, unit: .week, count: 0) == nil)
        check(P.duration(value: Int.max, unit: .month, count: 2) == nil)
        let renewal = P.renewal(price: "￥500", period: "1か月")
        check(renewal == "￥500 / 1か月（自動更新）")
        check(P.renewal(price: "￥5,000", period: "1年") == "￥5,000 / 1年（自動更新）")
        check(P.renewal(price: "", period: "1年") == nil)
        check(P.renewal(price: "￥500", period: nil) == nil)
        check(P.trial(eligible: true, isFreeTrial: true, duration: "7日", renewal: renewal) == "7日無料体験。その後 ￥500 / 1か月（自動更新）")
        check(P.trial(eligible: false, isFreeTrial: true, duration: "7日", renewal: renewal) == nil)
        check(P.trial(eligible: nil, isFreeTrial: true, duration: "7日", renewal: renewal) == nil)
        check(P.trial(eligible: true, isFreeTrial: false, duration: "7日", renewal: renewal) == nil)
        // 現在の月額・年額は無料体験なし。実際に返されたofferについてのみ表示する。
        check(P.trial(eligible: true, isFreeTrial: false, duration: nil, renewal: renewal) == nil)
        check(P.trial(eligible: true, isFreeTrial: false, duration: nil, renewal: P.renewal(price: "￥5,000", period: "1年")) == nil)
        check(P.trial(eligible: true, isFreeTrial: true, duration: nil, renewal: renewal) == nil)
        check(P.trial(eligible: true, isFreeTrial: true, duration: "7日", renewal: nil) == nil)
        let now = Date(timeIntervalSince1970: 1000)
        var request = ExternalPurchaseRequest(productID: "monthly", intendedUID: nil, receivedAt: now)
        check(request.bind(to: nil, now: now))
        check(request.intendedUID == nil)
        check(request.bind(to: "A", now: now))
        check(request.intendedUID == "A")
        check(request.bind(to: "A", now: now.addingTimeInterval(600)))
        check(!request.bind(to: "B", now: now))
        check(!request.bind(to: nil, now: now))
        check(!request.bind(to: "A", now: now.addingTimeInterval(601)))
        check(!request.bind(to: "A", now: now.addingTimeInterval(-1)))
        print("PASS \(n) subscription offer presentation assertions")
    }
}
