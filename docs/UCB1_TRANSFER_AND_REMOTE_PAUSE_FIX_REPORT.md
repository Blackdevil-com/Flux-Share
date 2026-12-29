# FluxShare — UCB1 Transfer & Sender-Side Pause/Resume Fix Report

**Date:** 2026-12-29  
**Branch:** `fix/ucb1-and-sender-pause`  
**Base Commit:** `0ed6ef4c6df454f9f3ec84bba6e0b29d755c0eb7` (`fix/order-dependent-accept-404`)  

---

## 1. Bug A — UCB1-Specific `HTTP 404: No active batch` Investigation

- Comparing `RoundRobinScheduler.schedule()` and `UCB1AdaptiveScheduler.schedule()` confirmed **neither** scheduler modifies `_activeBatchId`, calls `clearBatch()`, or issues HTTP requests.
- Both schedulers execute through the identical `TransferEngine._selectNextWork()` and `TransferEngine.start()` path.
- **Why UCB1 exposed the existing race:** When multiple peers exist, `UCB1` deterministically prioritizes unseen peers (`+infinity`) and ramps throughput quickly, hitting the pre-existing `Accept -> Start Transfer` / stale-`100%` completion race earlier. Those underlying root causes were addressed by `fix/large-file-no-active-batch` (`4df3721`) and `fix/order-dependent-accept-404` (`0ed6ef4`, `TransferStartGate`).
- Added regression tests running real `TransferEngine` + `LocalServer` with `UCB1AdaptiveScheduler` under both **Accept → Start Transfer** and **Start Transfer → Accept**, plus `RoundRobin` baseline.

---

## 2. Bug B — Sender-Side Pause/Resume (Confirmed Root Cause)

Three missing links broke sender-side pause/resume completely:
1. **`TransferSessionManager.pause()` / `resume()` (`lib/transfer/transfer_session_manager.dart:722-743`):** On the host (sender), both `_activeCoordinator` and `_activeSingleEngine` are `null`, so `pause()` and `resume()` were complete no-ops — they never broadcast `TRANSFER_PAUSED` / `TRANSFER_RESUMED` over WebSocket and never updated `_currentSnapshot.status` to `TransferStatus.paused`.
2. **`TransferSessionManager._updateHostSnapshot()` & `_handleHostControlMessage()`:** `_updateHostSnapshot()` hardcoded `status` to `completed / failed / transferring` (ignoring pause state), and `_handleHostControlMessage()` ignored incoming `TRANSFER_PAUSED` / `TRANSFER_RESUMED` events from receivers.
3. **`TransferEngine.handleSwarmControlMessage()` (`lib/transfer/transfer_engine.dart:741`):** Completely ignored incoming `TRANSFER_PAUSED` / `TRANSFER_RESUMED` events from the host!

### Fix Applied (Zero Protocol Changes — Reuses Existing Protocol v1 Events)
- **`lib/transfer/transfer_session_manager.dart`:**
  - Added `_isPaused` state (exposed via `isPaused`, reset on `startHostSession` and `cancel`).
  - Made `pause()` and `resume()` idempotent; in host mode, broadcasts canonical Protocol v1 `TRANSFER_PAUSED` / `TRANSFER_RESUMED` with `protocolVersion`, `sessionId`, `peerId`, and `timestamp`, and immediately updates `_currentSnapshot` (`status: paused`, `speedMbPerSec: 0.0`).
  - Handled incoming `TRANSFER_PAUSED` / `TRANSFER_RESUMED` in `_handleHostControlMessage()` so receiver-initiated pause/resume updates the host UI.
  - Updated `_updateHostSnapshot()` so incoming progress messages while paused never flip host status back to `transferring`.
- **`lib/transfer/transfer_engine.dart`:**
  - Added optional `notifyRemote = true` parameter to `pause()` / `resume()` so remote-triggered control messages do not echo back in a loop.
  - Handled `WsEventTypes.transferPaused` and `WsEventTypes.transferResumed` in `handleSwarmControlMessage()` with `sessionId` scoping.
- **`lib/network/websocket_service.dart`:**
  - Added optional `{String? sessionId, String? peerId}` parameters to `notifyTransferPaused()` and `notifyTransferResumed()` (100% backward compatible).

---

## 3. Validation Results

- `dart format`: clean on `lib/transfer/transfer_session_manager.dart`, `lib/transfer/transfer_engine.dart`, `lib/network/websocket_service.dart`, and `test/ucb1_and_sender_pause_regression_test.dart`.
- Focused regression tests (`test/ucb1_and_sender_pause_regression_test.dart`): **6 / 6 passed**.
- Full serial Flutter test suite (`flutter test --no-pub --reporter compact --concurrency=1`, 59 files): **396 / 396 passed** (exit code `0`, `02:13`).
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **70 infos** (71 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`4.6s`).
- `flutter build apk --release --no-pub`: **Succeeded** (`22.8 MB`, `3.0s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`19.4s`).
- `flutter build windows --release --no-pub`: **Succeeded** (`43.3s`).
- `pubspec.lock`: **unchanged**.

## 4. Remaining Limitations

- Live physical Windows ↔ Android testing of both sender-side Pause/Resume and UCB1 transfers (plus wiring `TransferStartGate` into `ReceiveFileScreen` after resolving uncommitted `[DEVICE_IDENTITY]` logs) remains pending.
