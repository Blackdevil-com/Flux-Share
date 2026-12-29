# FluxShare — Phase 10: UCB1 Adaptive Scheduler Report

**Date:** 2026-12-29  
**Branch:** `feature/adaptive-ucb1`  
**Base Commit:** `deea2fe2d5b4d93d29fed70fcfcf2ef717178fb1`  
**Scope:** Scheduler-only improvements (`lib/scheduler/ucb1_adaptive_scheduler.dart`); Protocol v1, RoundRobin, AIMD, cooperative forwarding, chunk format, UI, and checkpoints are untouched.

---

## 1. Previous Weaknesses (from Phase 7 Audit)

1. **Stationary mean lock-in:** Cumulative `cumulativeReward / observations` prevented adaptation when a fast peer degraded or a slow peer improved mid-transfer.
2. **Fixed `40 MB/s` reward ceiling:** Compressed rewards on slower Wi-Fi links (e.g. `0.5 MB/s` vs `2.0 MB/s` mapped to `0.0125` vs `0.05`) and saturated fast links above `40 MB/s`.
3. **Ineffective failure penalties:** Failures used `failurePenalty = 0.0` uniformly regardless of cause, and `TransferEngine._handleChunkFailure()` passed `Duration.zero`.
4. **Exploration constant doc drift:** Implementation used `1.41421356` (`sqrt(2)`), while `docs/IMPLEMENTATION_AUDIT.md` cited `1.0` and `docs/EXPERIMENTAL_EVALUATION.md` cited `2.0`.

---

## 2. Changes Implemented

### Authoritative Exploration Constant
- Standardized on `UCB1AdaptiveScheduler.defaultExplorationConstant = 1.41421356` (`sqrt(2)` — Auer et al., 2002, matched to `[0, 1]` reward bounds).
- Aligned `docs/IMPLEMENTATION_AUDIT.md` and `docs/EXPERIMENTAL_EVALUATION.md` to match.

### Non-Stationary Adaptation (Discounted-UCB1 + Throughput EMA)
- Added global exponential discounting (`discountFactor = 0.9`, configurable `(0, 1]`):
  - `effectiveObservations` and `discountedRewardSum` decay on each observation.
  - `_effectiveTotalObservations` decays alongside per-peer counts so stale arms lose confidence and recovering arms are naturally re-explored.
  - `emaThroughputMbPerSec` (`throughputEmaAlpha = 0.3`) smooths throughput observations to reduce oscillation with few samples.
- Unseen peers (`observations == 0`) continue to return `double.infinity` to guarantee initial exploration.
- Safe numerical floor (`max(1e-6, effectiveObservations)`, `max(1.0, effectiveTotalObservations)`) prevents `NaN`/`Infinity` on sampled peers.

### Adaptive Reward Normalization
- Enabled by default (`useAdaptiveNormalization = true`):
  - `effectiveNormalizationCeilingMbPerSec = max(1.0, _observedPeakThroughputMbPerSec)`.
  - Slowly relaxes `_observedPeakThroughputMbPerSec` with discounting so the reward scale adjusts downward if overall network conditions worsen.
  - Slow links (`0.5` vs `2.0 MB/s`) now show `0.25` vs `1.00` instead of `0.0125` vs `0.05`.
  - Fast links (`20` vs `80 MB/s`) scale beyond `40 MB/s` without artificial saturation.
- `referenceThroughputMbPerSec = 40.0` remains available when `useAdaptiveNormalization: false`.

### Differentiated, Recoverable Failure Penalties
- Added `TransferFailureKind` enum and deterministic `classifyFailure(String? errorMessage)`:
  - `missingChunk` (`404`, `not found`, `unavailable`): `-0.10` (chunk availability signal, not congestion)
  - `timeout` (`timeout`, `timed out`): `-0.15` (transient congestion/slowness)
  - `connectionFailure` (`connection`, `socket`, `refused`, `reset`, `unreachable`, `network`): `-0.25`
  - `peerDisconnected` (`disconnect`, `offline`, `closed`): `-0.35` (also filtered by `connectionStatus == 'disconnected'`)
  - `hashMismatch` (`hash`, `sha-256`, `sha256`, `checksum`, `integrity`, `mismatch`, `corrupt`): `-0.50`
  - `unknown`: `failurePenalty` (default `0.0`)
- Penalties decay via `discountFactor`, so no peer is permanently excluded after transient failures.
- Tracks `totalFailures`, `consecutiveFailures` (reset on success), and `lastFailureKind` on `PeerUCBStats`.

---

## 3. Known Limitations

- `TransferEngine._handleChunkFailure()` still passes `Duration.zero` because `OnChunkFailure` does not yet carry elapsed failure duration (left untouched to keep cooperative forwarding and transfer-engine paths strictly unmodified in Phase 10).
- On-device multi-peer benchmark comparisons between RoundRobin and Discounted-UCB1 remain pending physical hardware testbed execution.
- Uncommitted `[DEVICE_IDENTITY]` diagnostic instrumentation and generated plugin registrant files were intentionally left unstaged and untouched.

---

## 4. Validation Results

- `dart format`: clean on `lib/scheduler/ucb1_adaptive_scheduler.dart` and `test/ucb1_adaptive_scheduler_test.dart`.
- Focused tests (`test/ucb1_adaptive_scheduler_test.dart`, `test/p2p_transfer_engine_integration_test.dart`): **13 / 13 passed**.
- Full Flutter test suite (`flutter test --no-pub --reporter compact`, 52 files): **355 / 356 passed**; 1 transient timing flake under parallel CPU load in `test/custom_device_name_propagation_test.dart` passed **5 / 5** immediately on isolated re-run.
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **69 infos** (70 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`4.4s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`13.8s`).
- `pubspec.lock`: **unchanged**.
