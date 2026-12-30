# Score atomic regression harness (local only)
Copy ScoreAtomicQAView.swift into an isolated application source copy, after configuring the official Firebase Auth and Firestore emulator with a demo-* project, loopback endpoint, no actual cloud data or credentials. Authenticate fixture user before presenting ScoreAtomicQAView, launch with -ScoreAtomicQA.

Seed through emulator-only Admin API:
- gameRecords/score-atomic-record: valid GameRecord, createdBy and memberIDs include emulator fixture UID, no deletingBy.
- gameResults/score-atomic-result nested: valid GameResult with gameRecordID above, date, title, rate=50, basePoints=25000, playerIDs=["p1","p2","p3","p4"], no revision or settlementRule.
- gameRounds/score-atomic-old nested: gameRecordID and gameResultID above, roundNumber=1, no scoreRevision.
- Under the record, seed players/p1...p4 with valid name fields, not archived.
- Under the same record, gameResults/score-atomic-max-result: same valid GameResult fields and player IDs, with 20 gameRounds/max-1...max-20, correct path fields and roundNumber 1...20; scores need not be seeded for the limit test.
- scores/p1...p4 nested: correct path IDs and corresponding playerID, points [350,300,200,150], isResting=false; omit updatedAt to reproduce legacy score format.

Use fresh dedicated fixture for each run. This harness deletes only the named synthetic fixture result through real app code. Result is written into Documents/score-atomic-qa.txt. Do not use the actual TEST or PROD Firebase projects. For strict rules tests, read of deleted child records may correctly be denied instead of returning an empty snapshot; verify their absence via emulator Admin API additionally.

Other cases:
- Harness tests 20-round count and rejection of one invalid score (Int.max). The earlier strict Rules test denied this write on the server; the current candidate also rejects before sending the transaction, with no result revision or score changes. Rules denial remains independently covered by rules tests.
- Additional candidate check: seed a deletingBy marker or accountDeletionLocks/{uid}; transaction should fail and preserve existing score fields.
- Legacy 1.0 clients do not advance revision fields; mixed-version writes must not be considered fully protected. Rules enforcing revision changes and blocking legacy writes are required before claiming cross-device guarantees.


## Executed local test result (2026-12-29)
With the actual candidate ScoreTransactionStore and Firebase iOS SDK on iPhone 15 Pro / iOS 17.0
simulator, standard simulator signing, verified synthetic Auth login, official Auth and Firestore
emulators and the candidate restrictive Firestore Rules:

- First run: 15 checks passed (legacy timestamp decoding, complete server-acknowledged edit,
  stale editor, offline rejection, concurrent new round, duplicate retry, delete/renumber,
  deleted round not recreated, and result deletion).
- Extended run: 20 checks passed (adds Rules-denied single score causing all writes to fail,
  result revision and original scores unchanged, and server-count limit of 20 rounds).
- Independently verified in emulator Admin SDK that deleted result, round documents and
  their nested scores were absent, and all 20 limit-case round documents were unchanged.
- Test results use the actual transaction storage service in an isolated test harness;
  no production or TEST cloud data, no physical device, and no actual advertisement.
  The normal ScoreSheet UI is compiled; this particular harness does not cover keyboard
  gestures or manually typing the score. Synthetic user/fixture deleted and dedicated
  simulator shut down after checks.
