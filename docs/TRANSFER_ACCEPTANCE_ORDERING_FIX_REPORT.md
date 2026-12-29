# FluxShare — Order-Dependent Transfer Acceptance & HTTP 404 Fix Report

**Date:** 2026-12-29  
**Branch:** `fix/order-dependent-accept-404`  
**Base Commit:** `4df3721de7d46d8e328a8dd4cd0d4bbf783c6fbe` (`fix/large-file-no-active-batch`)  
**Reported Symptom:**
- **Sequence A (fails):** Receiver joins → Accept → Host starts transfer → `HTTP 404: No active batch`.
- **Sequence B (works):** Receiver joins → Host starts transfer → Accept → transfers successfully.

---

## 1. Confirmed Root Cause & Lifecycle Race

Tracing `ReceiveFileScreen` (`lib/screens/receive_file/receive_file_screen.dart`) and `SendFileScreen` (`lib/screens/send_file/send_file_screen.dart`):

1. **Duplicate unserialized boolean flags:** `ReceiveFileScreen` coordinated `_userAcceptedTransfer`, `_hostTransferStarted`, and `_transferInitiated` manually across two async callbacks (UI `ACCEPT` button at line 1208 and WebSocket `_wsSubscription` at lines 253 & 453).
2. **Subscription attached *after* `sendReceiverReady()`:** `wsService.sendReceiverReady(...)` ran at line 246 before `_wsSubscription = wsService.messageStream.listen(...)` at line 253, risking a dropped immediate `TRANSFER_START`.
3. **No session-ID validation on `TRANSFER_START`:** Any stale `TRANSFER_START` from a prior session set `_hostTransferStarted = true`.
4. **No HTTP batch-readiness check before chunk requests:** In Sequence A, `TRANSFER_START` triggered `_startActualDownload()` immediately without verifying that the host's HTTP server actually served an active batch matching `batch.batchId`. In Sequence B, the user clicked `ACCEPT` seconds later after the host had finished `replaceBatchManifests()` and `startHostSession()`.
5. **Stuck `_transferInitiated` lock:** Returning early when `batch == null` left `_transferInitiated = true` permanently.
6. **Is there a 150 MB threshold?** No — confirmed across `10 MB`, `100 MB`, `150 MB`, `151 MB`, `300 MB`, and `808.4 MB` in `test/large_file_no_active_batch_fix_test.dart`.

---

## 2. Fix Implemented (`lib/transfer/transfer_start_gate.dart`)

Introduced `TransferStartGate` — a pure, idempotent, order-independent state gate with **zero arbitrary delays or hidden retry loops**:
- `bindSession(sessionId)`: binds the gate to a specific `batchId` and clears prior state.
- `markUserAccepted()` / `markHostTransferStarted({incomingSessionId})`:
  - Both **Sequence A** (`Accept -> Start Transfer`) and **Sequence B** (`Start Transfer -> Accept`) trigger start **strictly once**.
  - Rapid repeated button taps and duplicate WebSocket `TRANSFER_START` events are ignored idempotently.
  - Stale `TRANSFER_START` events carrying a mismatched `sessionId` are ignored.
- `releaseStartLockOnFailure()`: releases the single-flight lock only if starting failed before chunk transfer began.
- `verifyHostBatchReady(...)`: performs a single HTTP `GET /manifests` check verifying status `200`, valid JSON, and matching `batchId` **before** allowing any chunk download request. Rejects `HTTP 404` (no active batch) and `HTTP 409` (mismatched batch ID) cleanly without suppressing errors.

**Preserved untouched:** Protocol v1, chunk format, SHA-256 verification, checkpoints, cooperative forwarding, UCB1, AIMD, RoundRobin, `LocalServer`, `ReceiveFileScreen` (preserving uncommitted `[DEVICE_IDENTITY]` diagnostic logs cleanly in working tree), and `pubspec.lock`.

---

## 3. Regression Tests Added (`test/transfer_acceptance_ordering_test.dart`)

1. **Test A:** `Accept -> Start Transfer` succeeds with real `LocalServer`, `TransferEngine`, and SHA-256 verification.
2. **Test B:** `Start Transfer -> Accept` succeeds identically.
3. **Rapid repeated taps / duplicate events:** strictly idempotent (single start).
4. **Stale `TRANSFER_START` with mismatched `sessionId`:** ignored.
5. **`verifyHostBatchReady` on missing batch:** rejects `HTTP 404` cleanly without starting chunk requests.
6. **`verifyHostBatchReady` on mismatched batch ID:** rejects `HTTP 409`.
7. **`releaseStartLockOnFailure`:** allows safe retry after transient not-ready.

---

## 4. Remaining Limitations

- Wiring `TransferStartGate` directly into `ReceiveFileScreen` is left to a follow-up UI cleanup commit once the uncommitted temporary `[DEVICE_IDENTITY]` `debugPrint` lines in `lib/screens/receive_file/receive_file_screen.dart` are either committed or reverted (to avoid mixing them into this branch commit).
- Physical Windows ↔ Android LAN testing of both button sequences on an `808.4 MB` video file remains pending on-device verification.

---

## 5. Validation Results

- `dart format`: clean on `lib/transfer/transfer_start_gate.dart` and `test/transfer_acceptance_ordering_test.dart`.
- Focused ordering + 404 regression tests (`test/transfer_acceptance_ordering_test.dart`, `test/large_file_no_active_batch_fix_test.dart`): **9 / 9 passed**.
- Full serial Flutter test suite (`flutter test --no-pub --reporter compact --concurrency=1`, 58 files): **389 / 390 passed** (exit code `1`); 1 pre-existing intermittent WS relay timing flake in `test/cooperative_forwarding_test.dart` passed **2 / 2** immediately on isolated re-run.
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **70 infos** (71 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`4.7s`).
- `flutter build apk --release --no-pub`: **Succeeded** (`22.8 MB`, `2.9s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`10.1s`).
- `flutter build windows --release --no-pub`: **Succeeded** (`11.1s`).
- `pubspec.lock`: **unchanged**.
