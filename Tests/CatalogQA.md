# Catalog transaction QA (local only)

Copy CatalogQA.swift into an isolated application target alongside the ScoreAtomicQAView
harness. Call `await CatalogQA.run()` after emulator authentication. The harness
requires a demo-* Firebase project and loopback Firestore host, SSL off, a signed-in
synthetic verified user. Report: Documents/catalog-qa.txt.

Seed three **unique, dedicated** emulator-only records including the fixture UID in
createdBy/memberIDs. All are valid GameRecord documents, no deletingBy or
catalogRevision.

* catalog-qa-record: empty of children.
* catalog-qa-player-limit: 9 Player documents p1...p9, names P1...P9, no archived field.
* catalog-qa-result-limit: one Player document cap1 with name Cap1; 99 GameResult
  documents cap-result-1...99 with date, gameRecordID=parent ID, title, rate=50,
  basePoints=25000, playerIDs=["cap1"]. No nested rounds necessary.

Use only the local official Firebase Auth and Firestore emulators and updated Rules.
Clean up synthetic fixture records and user via the local emulator Admin SDK after
the test. The tests use candidate storage methods, not a substitute database.
UI tap/wireless-device operations are not automated here. The same submission ID
covers retry while the same form remains active; it does not claim exactly-once
across process termination or a fresh form open.

## Executed (2026-12-29, iOS 17.0 simulator)

17/17 assertions passed in the combined isolated candidate application against
official loopback Firebase Auth/Firestore emulators using the strict candidate
Rules. Actual Swift FirestoreStorage/CatalogTransactionStore methods exercised:
name/title length rejection, legacy revision initialization, server-acknowledged
player create/rename and atomic result+record metadata, same-ID retries without
duplicate writes, offline rejection without local queued partial writes, duplicate
name concurrency, archival with retained identity, rejection of referenced player
deletion and archived/missing player result creation, concurrent result creation
versus archival, concurrent server limits of 10 active players and 100 results.

Independent emulator Admin SDK checks confirmed the retained player ID/name,
archived document, absent failed/offline writes, duplicate name count=1,
active player count=10, result count=100, and no orphaned reference following the
concurrent result/archival race. All three synthetic records and descendants
were removed and their absence verified. No cloud project, physical device or
GitHub operation was involved.

Scope: the UI includes save-in-progress guards, stable submission IDs while a
form is open, and dismisses only after server acknowledgement. This harness
invokes the actual storage services, not manual UI taps. A fresh form or process
after an interrupted response has a new request ID; duplicate suppression across
reinstallation/process termination is not claimed. Candidate Rules require
catalog revisions and disallow physical player deletion; validating every
arbitrary roster document at Rules level exceeds the per-operation access budget
for a ten-player roster, so the candidate transactions perform that validation.
An intentionally modified authorized group-member client may still create
malformed references; cross-group access remains denied. No existing record is
rewritten or physically removed to implement player archival.
