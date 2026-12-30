//
//  ReviewEntitlementScopeTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
@main struct ReviewEntitlementScopeTests {
 static func main() throws {
  let empty = try RecordQueryScope(claims: [:])
  let normal = try RecordQueryScope(claims: ["reviewQA": false])
  let review = try RecordQueryScope(claims: ["reviewQA": true])
  precondition(empty.subscriptionEntitlementsCollection == "subscriptionEntitlements")
  precondition(normal.subscriptionEntitlementsCollection == "subscriptionEntitlements")
  precondition(review.subscriptionEntitlementsCollection == "reviewSubscriptionEntitlements")
  for invalid: Any in ["true", 1, NSNull()] {
   do { _ = try RecordQueryScope(claims: ["reviewQA": invalid]); preconditionFailure("invalid claim was accepted") }
   catch is RecordQueryScope.ClaimError {}
  }
  print("PASS 6 signed claim scope routing checks")
 }
}
