# FluxShare — Sender Transfer Statistics & Scheduler Configuration Fix Report

**Branch:** `fix/ucb1-and-sender-pause`  
**Base Commit:** `60a7a70cfb32851959fc773d516ab1ac02bb783f`  
**Date:** 2026-12-29

## 1. Root Cause Analysis

### Bug 1 — Sender duration `01:52` and average speed `Completed`
- Prior to commit `179ed12`, `TransferCompleteScreen` defaulted to hardcoded mock values (`durationText = '01:52'`, `avgSpeedText = '42 MB/s'`, `chunkCount = 42`), and `TransferProgressScreen._navigateToComplete()` passed `'Completed'` whenever `TransferSessionManager` zeroed live `speedMbPerSec` on completion.
- Prior to commit `60a7a70`, the receiver's `TRANSFER_COMPLETED` payload did not carry confirmed `durationMs`, `elapsedSeconds`, or `averageSpeedMbPerSec`.
- **In this commit:** added monotonic `Stopwatch` tracking in both `BatchTransferCoordinator` and `TransferSessionManager` (paused during pause intervals, reset on every new session), and standardized displayed average speed to two decimal places (`12.45 MB/s`). Receiver-side statistics remain intact.

### Bug 2 — UCB1 selected in Settings, but Transfer Details displayed `ROUND-ROBIN`
- `TransferEngine` **was** actually instantiating and running `UCB1AdaptiveScheduler` when passed from `AppSettings.createConfiguredScheduler()`.
- **The mismatch was in scheduler identity propagation and `TransferDetailsScreen`:**
  1. `TransferEngine` previously logged `scheduler.runtimeType` as `'ucb1adaptive'` only into receiver-side `MetricsCollector`, with no `[SCHEDULER_CONFIG]` log or selection counter.
  2. `BatchTransferCoordinator` neither saved `schedulerMode` in `Transfer.chunkStats` nor sent `schedulerMode` inside `TRANSFER_COMPLETED` to the sender.
  3. On the **sender**, `TransferEngine` never runs, so `MetricsCollector` had no entry for the transfer.
  4. `TransferCompleteScreen`, `HistoryScreen`, and `TransfersScreen` did not pass `schedulerMode` into `TransferDetailsScreen`.
  5. `TransferDetailsScreen` blindly read `MetricsCollector.getHistory().last` (ignoring `fileInfo.id`) and fell back to `'ROUND-ROBIN'` whenever `effectiveMetrics` was null.

## 2. Fixes Implemented

- [transfer_engine.dart](file:///d:/Projects/Flux%20Share/lib/transfer/transfer_engine.dart):
  - Added canonical `instantiatedSchedulerMode` (`'ucb1-adaptive'`, `'sequential-priority'`, `'round-robin'`), `configuredSchedulerMode`, `schedulerFallbackReason` (`'none'` vs `'default_constructor_round_robin'`), and `schedulerSelectionCount`.
  - Added `[SCHEDULER_CONFIG]` structured logs on `start()` and completion.
  - No changes made to UCB1 algorithm mathematics.
- [batch_transfer_coordinator.dart](file:///d:/Projects/Flux%20Share/lib/transfer/batch_transfer_coordinator.dart):
  - Switched active elapsed-time tracking to monotonic `Stopwatch` (paused/resumed cleanly).
  - Passed `configuredSchedulerMode` into `TransferEngine`.
  - Saved immutable `schedulerMode` in `Transfer.chunkStats` and transmitted `schedulerMode` in `TRANSFER_COMPLETED`.
- [transfer_session_manager.dart](file:///d:/Projects/Flux%20Share/lib/transfer/transfer_session_manager.dart):
  - Added monotonic `Stopwatch` tracking and `schedulerMode` on `TransferProgressSnapshot`.
  - Adopted confirmed `schedulerMode`, `durationMs`, `elapsedSeconds`, and `averageSpeedMbPerSec` from `TRANSFER_COMPLETED`, cleared cleanly between sessions.
  - Formatted `formattedAverageSpeed` with two decimal places (`12.45 MB/s`).
- [transfer_progress_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/transfer/transfer_progress_screen.dart):
  - Passed immutable `schedulerMode`, `durationText`, `avgSpeedText` (`xx.xx MB/s`), and `chunkCount` to `TransferCompleteScreen` and `TransferRepository`.
- [transfer_complete_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/transfer/transfer_complete_screen.dart):
  - Passed `schedulerMode`, `chunkCount`, and `retryCount` through to `TransferDetailsScreen`.
- [transfer_details_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/transfer/transfer_details_screen.dart):
  - Preferred explicit immutable per-transfer `schedulerMode`, `durationText`, `avgSpeedText`, `chunkCount`, and `retryCount`.
  - Matched `MetricsCollector` history by `fileInfo.id` rather than blindly reading `.last`.
  - Changed unknown scheduler fallback from `'ROUND-ROBIN'` to `'UNKNOWN'`.
- [history_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/history/history_screen.dart) & [transfers_screen.dart](file:///d:/Projects/Flux%20Share/lib/screens/transfers/transfers_screen.dart):
  - Passed immutable `schedulerMode`, `chunkCount`, `retryCount`, and `avgSpeedText` from historical `Transfer` records.

## 3. Regression Tests Added

- [scheduler_config_and_sender_stats_test.dart](file:///d:/Projects/Flux%20Share/test/scheduler_config_and_sender_stats_test.dart):
  - `AppSettings` persists UCB1, Sequential, and RoundRobin across reload and instantiates exact classes.
  - Invalid scheduler mode is rejected without overwriting valid persisted selection.
  - `TransferEngine` records `instantiatedSchedulerMode == 'ucb1-adaptive'`, `schedulerFallbackReason == 'none'`, and `schedulerSelectionCount >= chunkCount`.
  - Omitted scheduler explicitly reports `default_constructor_round_robin`.
  - Previous session statistics and `schedulerMode` do not leak into subsequent host sessions.
  - `TransferDetailsScreen` displays `UCB1-ADAPTIVE` even after Settings changes to `round-robin`.
  - `TransferDetailsScreen` displays `UNKNOWN` rather than silently defaulting to `ROUND-ROBIN`.

## 4. Limitations

- Physical Android ↔ Windows re-testing has not been executed in this session; install freshly built APK and Windows EXE binaries from this commit to verify live on devices.
