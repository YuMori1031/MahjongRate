#!/bin/sh
#
#  run-ad-consent-tests.sh
#  MahjongRate
#
#  Created by Yusuke Mori on 2026/12/31.
#

set -eu
cd "$(dirname "$0")/.."
TMP="$(mktemp -d /tmp/mahjong-ad-consent.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
swiftc -swift-version 6 MahjongRate/Services/AdConsentFlow.swift Tests/AdConsentFlowTests.swift -o "$TMP/test"
"$TMP/test"
swiftc -swift-version 6 MahjongRate/Services/AdConfiguration.swift Tests/AdConfigurationTests.swift -o "$TMP/config-test"
"$TMP/config-test"
swiftc -swift-version 6 MahjongRate/Services/AdPlacementPolicy.swift Tests/AdPlacementPolicyTests.swift -o "$TMP/placement-test"
"$TMP/placement-test"
swiftc -swift-version 6 MahjongRate/Services/AdConsentFlow.swift Tests/SubscriptionAdGateTests.swift -o "$TMP/subscription-gate-test"
"$TMP/subscription-gate-test"
