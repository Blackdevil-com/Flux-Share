# FluxShare — Large File Transfer `HTTP 404: No active batch` Fix Report

**Date:** 2026-12-29  
**Branch:** `fix/large-file-no-active-batch`  
**Base Commit:** `4d05623f7e98b41d6bcca2a15a886ef227bbab9f` (`feature/release-performance-benchmarks`)  
**Reported Symptom:** On large files (e.g., `MS Dhoni The Untold Story 2016 HD.mp4`, `808.4 MB`), sender showed `"Transfer Complete"` while receiver stayed at `0%` with `HTTP 404 from host_192.168.31.82: No active batch`.

---

## 1. Investigation Summary (Is There a 150 MB Threshold?)

**No.** Searching `lib/` confirmed:
- Zero 150 MB thresholds, batch-size caps, or chunk-ID overflows exist.
- All file sizes (`10 MB`, `100 MB`, `150 MB`, `151 MB`, `300 MB`, `808.4 MB`) produce exact contiguous chunk offsets summing to `fileSize`.
- `HTTP 404: No active batch` (`lib/network/local_server.dart:446-456`) is emitted **only** when `LocalServer._activeBatchId == null` — i.e., after `LocalServer.clearBatch()` has been called!

## 2. Exact Root Cause (2 Compounding Bugs)

### Bug A — Stale `100.0%` Receiver Progress Inherited Across Batches
- `LocalServer.replaceBatchManifests()` (`lib/network/local_server.dart:128-166`) cleared `_manifests`, `_sourceFiles`, and `_completedFilesByPeer`, **but did not reset `progressPercent` / `bytesReceived` on already-connected receivers in `_connectedReceivers`**.
- `TransferSessionManager.startHostSession()` (`lib/transfer/transfer_session_manager.dart:180-187`) blindly copied `cr.progressPercent` (**`100.0%` from a previous completed transfer!**) into `_hostReceiverProgress[cr.peerId]`.
- On the very first `_updateHostSnapshot()`, `isAllCompleted` immediately evaluated to `true` even though the receiver had downloaded **0 bytes** of the new batch!
- `TransferProgressScreen._onTransferSuccess()` (`lib/screens/transfer/transfer_progress_screen.dart:377`) then displayed **"Transfer Complete"** and immediately called **`LocalServer().clearBatch(notify: false)`** — setting `_activeBatchId = null`!
- When the Android receiver requested chunk 0 milliseconds later, the host returned **`HTTP 404: No active batch`**.

### Bug B — Completion Check Did Not Verify Confirmed Bytes
- `TransferSessionManager._updateHostSnapshot()` (`lib/transfer/transfer_session_manager.dart:604-613`) checked only `(_hostReceiverProgress[id] ?? 0.0) >= 100.0`, allowing a bogus or zero-byte `100%` progress report to declare a non-empty file complete.

## 3. Minimal Targeted Fix (`lib/transfer/transfer_session_manager.dart`)

1. **`startHostSession()`:** Always initialize every connected receiver in `_hostReceiverProgress[cr.peerId] = 0.0` and `_hostReceiverBytes[cr.peerId] = 0` for each new host batch — never inheriting stale `100.0%` from `LocalServer.connectedReceivers`.
2. **`_updateHostSnapshot()`:** Require `receiverConfirmedComplete(id)` (`progress >= 100.0` **AND** `(totalBytes == 0 || (_hostReceiverBytes[id] ?? 0) >= totalBytes)`) for every expected/tracked receiver before declaring `isAllCompleted`.
3. **Preserved untouched:** Protocol v1, chunk size/format, SHA-256 verification, checkpoints, cooperative forwarding, UCB1, AIMD, RoundRobin, `LocalServer` (and its uncommitted `[DEVICE_IDENTITY]` instrumentation), UI, and `pubspec.lock`.

## 4. Regression Tests Added (`test/large_file_no_active_batch_fix_test.dart`)

1. Exact chunk-count/offset arithmetic across `10 MB`, `100 MB`, `150 MB`, `151 MB`, `300 MB`, and `808.4 MB`.
2. Stale `100%` receiver from Transfer 1 reset to `0% / 0 bytes` when Transfer 2 (`808.4 MB`) starts; `activeBatchId` remains alive.
3. Bogus `TRANSFER_PROGRESS` (`percent: 100.0`, `bytesTransferred: 0`) refused for completion on a non-empty file; only real `TRANSFER_COMPLETED` completes the host session.
4. Real `LocalServer` + `TransferEngine` loopback transfer keeps `hasActiveBatch == true` and passes whole-file SHA-256 verification.

## 5. Validation Results

- `dart format`: clean on `lib/transfer/transfer_session_manager.dart` and `test/large_file_no_active_batch_fix_test.dart`.
- Focused regression tests (`test/large_file_no_active_batch_fix_test.dart`, `test/batch_transfer_http404_and_lifecycle_test.dart`, `test/completion_loop_and_multireceiver_test.dart`, `test/transfer_percentage_synchronization_test.dart`): **25 / 25 passed**.
- Full serial Flutter test suite (`flutter test --no-pub --reporter compact --concurrency=1`, 57 files): **384 / 384 passed** (exit code `0`, `02:11`).
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **70 infos** (71 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`4.0s`).
- `flutter build apk --release --no-pub`: **Succeeded** (`22.8 MB`, `4.1s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`13.8s`).
- `flutter build windows --release --no-pub`: **Succeeded** (`36.2s`).
- `pubspec.lock`: **unchanged**.

## 6. Remaining Limitations

- Physical Windows ↔ Android LAN verification with an actual `808.4 MB` video file remains pending on-device testing after reinstalling the updated binaries.
