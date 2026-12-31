# Optional daily retention maintenance (local candidate only)
Baseline d882faf269449079389ecc56bc7c18e08a93f46b. Existing unverified signup
sweep implementation, schedule (hourly Asia/Tokyo), resources, and its
success/error semantics are preserved. The additional maintenance hook is
called only after an original successful sweep, with its own catch/log.
The existing live scheduler was intentionally not deployed in release work:
compare actual live revision/behavior first; no scheduler/IAM/index/TTL or
runtime control changes have been made by this candidate.

## Activation and legal hold
Default disabled. A separately authorized operator must review the actual
retention policy, current data, existing scheduler, cost and backup/rollback,
then create the exact server-only Firestore policy document:
retentionMaintenance/control with {schemaVersion:1, enabled:true,
globalHold:false}. Absence, malformed fields, enabled:false or globalHold:true
prevents destructive retention; no daily gate write when absent/disabled.
Global hold or disable is re-read inside each destructive transaction.
For a specific legally preserved document, add legalHold:true (or any
otherwise unknown field) by authorized server administration. Both hash
tombstones and account locks require strict exact known shape, so such rows
remain until separately reviewed. Do not remove a hold automatically.
Retention periods are operational recommendations, not legal determinations.

## Limits and failure behavior
- Same existing hourly scheduler; no new scheduled function. One attempt per
  Asia/Tokyo calendar day using constant retentionMaintenance/daily document,
  conditional transaction and 2h lease. Default disabled incurs only
  bounded control read if sufficient old-workload budget remains.
- The daily hook skips if less than 5 seconds remains of a 40-second
  invocation-start budget, stops before additional work at the deadline,
  and rechecks deadline within destructive transactions. Underlying Firebase
  RPCs cannot be interrupted by this soft wall-clock bound; actual platform
  timeout remains unchanged. Gate lease allows next-day recovery if killed.
- At most 25 old hash rows ordinary, 25 review and 3 account lock candidates
  each attempted day. Replay per-domain batch one transaction maxAttempts:1.
  Account lock helper maxAttempts:1 when scheduled. Claim maxAttempts:3,
  finish maxAttempts:1. No unbounded loops or new paid service. Existing
  unverified sweep's pre-existing workload is unchanged, not newly capped.
- Timestamp-only cursors progress bounded pages and wrap after a short
  page; no raw UID or purchase identifier in maintenance metadata.
  Rows sharing the exact same timestamp at a page boundary may be deferred;
  malformed/legally held rows or outages can delay cleanup indefinitely.
  Manual aggregate-only backlog review and approved remediation may be
  needed. No automatic deletion of unknown fields or malformed documents.
- Missing index, read failure, Storage/Auth outage or malformed gate
  fails closed and stops candidate work; no broad fallback scan. Retry
  next JST day, not a same-day retry burst. Indexes used are existing
  ordinary single-field indexes and existing author/pending collection-group
  indexes; verify live readiness separately. Counts only logged.
- Daily gate docs contain schema/day, random process lease token, lease time
  and 3 Timestamp/null cursors. The gate is constant, no UID-linked history.

## What may be removed
- Scope-separated subscriptionReplayTombstones and
  reviewSubscriptionReplayTombstones: exact SHA-256 ID and
  {schemaVersion:1, expiresAt:Timestamp}, positive timestamp at/before now.
  Hashes remain pseudonymous; no raw account/transaction/token in tombstone.
  No notification dedup state, old ledger records, QA account locks,
  incomplete/error/legacy account locks or other collections are removed.
- accountDeletionLocks: ordinary only, explicit completed version1,
  >=30d trusted completion timestamp, no extra fields, exact absent Auth
  (typed user-not-found twice), unchanged lock, no review marker/membership/
  pending/author refs, no profile/lease/entitlement/raw ledger/chain,
  no retained inviteAttempts or recordDeletionLocks, no exact owned
  jpg/jpeg/png Storage object, and policy/lease/time still valid in txn.
  Related inviteAttempts/record deletion locks themselves are intentionally
  not deleted. Auth and Firestore cannot be atomic; never reuse deleted UID
  by Admin import/custom Auth/create. Old Firebase tokens should be expired
  by 30d; this is not an absolute guarantee against externally reissued UID.

## Future rollout gate
Review actual retained data count, legal holds, backup/rollback and old
device compatibility first. Deploy only with new approval. Keep control
absent/disabled until separately verified deployed scheduler and production
policy approval; review one daily execution and costs before continued use.
No TTL policy or AWS/Cloud Scheduler/IAM changes required by code itself.
No real cloud access or settings modification occurred during local tests.

## Verification
Official local demo Auth/Firestore/Storage. New integrated retention
maintenance 15/15; previous account lock 17/17, replay 10/10, unverified
sweep 26/26 (test-only demo project guard adapted to shared loopback; actual
sweep code unchanged). Full TypeScript/lint PASS. Strict and review bridge
Rules verified client access denied for both constant maintenance docs.
No actual cloud scheduler execution or missing-live-index behavior proved;
the error path uses the same fail-closed exception handling demonstrated by
transient Auth failure and unchanged unverified query-failure tests.
