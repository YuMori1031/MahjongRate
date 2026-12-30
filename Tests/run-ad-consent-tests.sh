#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
TMP="$(mktemp -d /tmp/mahjong-ad-consent.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
swiftc -swift-version 6 MahjongRate/Services/AdConsentFlow.swift Tests/AdConsentFlowTests.swift -o "$TMP/test"
"$TMP/test"
swiftc -swift-version 6 MahjongRate/Services/AdConfiguration.swift Tests/AdConfigurationTests.swift -o "$TMP/config-test"
"$TMP/config-test"
