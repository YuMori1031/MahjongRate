#!/bin/sh
#
#  run-calculation-tests.sh
#  MahjongRate
#
#  Created by Yusuke Mori on 2026/12/31.
#

set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mahjong-calculation.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
# Only remove the Firestore import/property wrappers from verbatim model source;
# calculation methods and stored fields are identical to the application's code.
for f in GameResult Score Settlement PlayerStatistics; do
  sed -e '/^import FirebaseFirestore$/d' -e 's/@DocumentID //g' -e 's/@ServerTimestamp //g' "MahjongRate/Models/$f.swift" > "$tmp/$f.swift"
done
printf 'import Foundation\nstruct Timestamp: Codable {}\n' > "$tmp/FirebaseTypesShim.swift"
swiftc "$tmp/"*.swift Tests/CalculationRegression.swift -o "$tmp/calculation"
"$tmp/calculation"
