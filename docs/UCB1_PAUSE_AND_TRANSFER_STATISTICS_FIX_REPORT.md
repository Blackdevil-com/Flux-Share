# FluxShare — UCB1, Sender Pause, and Transfer Statistics Investigation & Fix Report

**Branch:** `fix/ucb1-and-sender-pause`  
**Base Commit:** `c457883d6ca35541c5fd8f8089727dd310d2e1e6`  
**Date:** 2026-12-29

## 1. Executive Summary

Three real-device issues reported on Windows/Android testing were investigated:

1. **Bug 1 — UCB1 transfers fail with `HTTP 404: No active batch` while sequential works:**  
   Code-level audit of `UCB1AdaptiveScheduler`, `SequentialPriorityScheduler`, `RoundRobinScheduler`, `TransferEngine`, `TransferWorker`, `ChunkDownloader`, `LocalServer`, `SendFileScreen`, and `ReceiveFileScreen` confirmed **no UCB1-specific bug** that clears or alters the active batch, `fileId`, `batchId`, URL, or headers. Both schedulers emit identically typed `ScheduledChunk(chunkId, peer)` values through the exact same HTTP download path. The reported `No active batch` error matches the stale-100% premature host completion / `clearBatch()` bug fixed in `4df3721` (and earlier builds running before `4df3721`/`c457883`). Loopback parity tests across `SequentialPriorityScheduler`, `RoundRobinScheduler`, and `UCB1AdaptiveScheduler` all pass with SHA-256 verification and zero 404 errors.
2. **Bug 2 — Sender-side Pause immediately reverses itself:**  
   `TransferSessionManager.pause()`/`resume()` was introduced in `c457883`. In this follow-up we hardened three remaining paths:
   - `TransferSessionManager._handleHostControlMessage()` now ignores self-echoed `TRANSFER_PAUSED` / `TRANSFER_RESUMED` messages originating from the host's own `localPeerId`.
   - `TransferSessionManager` now pauses and resumes its active transfer duration clock alongside `_isPaused`, so paused intervals do not inflate duration or depress average speed.
   - `TransferProgressScreen._togglePauseResume()` now derives pause/resume intent directly from `TransferSessionManager.instance.isPaused` (when a session is active) rather than a potentially stale local boolean toggle.
3. **Bug 3 — Duration repeatedly displays `1:52` and Average Speed displays `Completed`:**  
   - **Root cause A:** `TransferCompleteScreen` had hardcoded mock defaults `durationText = '01:52'`, `avgSpeedText = '42 MB/s'`, and `chunkCount = 42` (`TransferDetailsScreen` had the same `'01:52'` / `'42 MB/s'` defaults). `TransferProgressScreen._navigateToComplete()` never passed `durationText` or `chunkCount`.
   - **Root cause B:** `TransferSessionManager._updateHostSnapshot()` intentionally zeroes live `speedMbPerSec` to `0.0` on completion. `TransferProgressScreen._navigateToComplete()` checked `_speedMbPerSec > 0 ? ... : 'Completed'`, causing `'Completed'` to render on every sender completion screen.
   - **Fix:** Added authoritative active-duration and average-speed tracking (`elapsedSeconds`, `averageSpeedMbPerSec`, `formattedDuration`, `formattedAverageSpeed`, `formatDurationSeconds()`, `computeAverageSpeedMbPerSec()` with zero-duration division guard) to `TransferProgressSnapshot` / `TransferSessionManager`, wired real `durationText`, `avgSpeedText`, and `chunkCount` through `TransferProgressScreen._navigateToComplete()`, and replaced mock defaults in `TransferCompleteScreen` and `TransferDetailsScreen`.

## 2. Changed Files

- [transfer_session_manager.dart](file:///d:/Projects/Flux%20Share/lib/transfer/transfer_session_manager.dart)
- [transfer_progress_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/transfer/transfer_progress_screen.dart)
- [transfer_complete_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/transfer/transfer_complete_screen.dart)
- [transfer_details_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/transfer/transfer_details_screen.dart)
- [ucb1_pause_and_statistics_regression_test.dart](file:///d:/Projects/Flux%20Share/test/ucb1_pause_and_statistics_regression_test.dart)
- [progress.txt](file:///d:/Projects/Flux%20Share/docs/ralph/progress.txt)
- [UCB1_PAUSE_AND_TRANSFER_STATISTICS_FIX_REPORT.md](file:///d:/Projects/Flux%20Share/docs/UCB1_PAUSE_AND_TRANSFER_STATISTICS_FIX_REPORT.md)

## 3. Validation Results

- **Focused regression tests:** `flutter test --no-pub --reporter compact test/ucb1_pause_and_statistics_regression_test.dart` → **6/6 passed**
- **Full serial test suite:** `flutter test --no-pub --reporter compact --concurrency=1` → **402/402 passed** (exit code `0`)
- **Static analysis:** `flutter analyze --no-pub` → **0 errors** (71 pre-existing issues baseline: 1 warning, 70 infos)
- **Android debug APK:** `build\app\outputs\flutter-apk\app-debug.apk` (succeeded in 4.3s)
- **Android release APK:** `build\app\outputs\flutter-apk\app-release.apk` (22.8 MB, succeeded in 2.6s)
- **Windows debug exe:** `build\windows\x64\runner\Debug\fluxshare.exe` (succeeded in 16.5s)
- **Windows release exe:** `build\windows\x64\runner\Release\fluxshare.exe` (succeeded in 31.5s)
- **`pubspec.lock`:** unchanged

## 4. Known Remaining Follow-Up (Out of Scope for This Commit)

- `lib/transfer/transfer_start_gate.dart` (added in `0ed6ef4`) is still not wired into `lib/screens/receive_file/receive_file_screen.dart` because that file currently contains uncommitted temporary `[DEVICE_IDENTITY]` diagnostic `debugPrint` statements that must remain untouched and uncommitted.
- Physical Android ↔ Windows re-testing must be performed **after reinstalling freshly built binaries from this commit**.
