# FluxShare — Phase 11: AIMD Adaptive Concurrency Refinement Report

**Date:** 2026-12-29  
**Branch:** `feature/aimd-refinement`  
**Base Commit:** `fb9f09405f6298da80e113e1a2ff6825c9ca0134` (`feature/adaptive-ucb1`)  
**Scope:** Transport-layer `PeerConcurrencyManager` refinement + 1-line `failureReason` forwarding in `TransferEngine._handleChunkFailure()`. UCB1, RoundRobin, Protocol v1, chunk format, cooperative forwarding, platform adapters, UI, and checkpoints are untouched.

---

## 1. Existing Behaviour & Audit Findings

- **Initialization:** `PeerConcurrencyState.allowedConcurrency` was hardcoded to `2` (`minConcurrency = 1`, `maxConcurrency = 8`), which is a sound slow-start default when `concurrentWorkers = 5` (reaches 3 after 2 successes, 4 after 4, 5 after 6). However, it was not configurable or clamped.
- **Failure blindness:** `markRequestFailure(String peerId)` ignored `TransferFailureReason`, halving concurrency and incrementing the cooldown streak for HTTP `404` (`notFound`), `sha256Mismatch`, and local/lifecycle errors (`cancelled`, `diskWriteFailure`).
- **Fixed cooldown:** 3 consecutive failures always applied a flat `10s` cooldown with no exponential backoff on repeated failures, no deterministic clock injection, and no helper to query remaining cooldown.

---

## 2. New Concurrency, Failure & Cooldown Policy

### Initialization
- Kept default **`initialConcurrency = 2`** (slow-start probing prevents overloading weak peers at transfer start while ramping smoothly toward `concurrentWorkers = 5`).
- Added constructor validation (`minConcurrency >= 1`, `maxConcurrency >= minConcurrency`, `failureCooldownThreshold >= 1`, `successStreakForIncrease >= 1`) and clamping of `initialConcurrency` into `[minConcurrency, maxConcurrency]`.
- Added injectable `int Function()? clockMillis` for deterministic cooldown testing.

### Failure Classification (reuses existing `TransferFailureReason`)

| Failure Reason | Multiplicative Decrease (`~/ 2`) | Cooldown Streak | Rationale |
|---|---|---|---|
| `timeoutConnection`, `timeoutHeaders`, `timeoutBody`, `httpError`, `connectionRefused`, `unknown`, `null` | **Yes** | **Yes** | Congestion / transport reachability signals |
| `sha256Mismatch`, `lengthMismatch` | **No** | **Yes** | Integrity failures indicate corrupt payloads, not link congestion; repeated failures still cool down the peer |
| `notFound` (HTTP 404) | **No** | **No** | Chunk availability signal only; recorded in `nonCongestionFailures` |
| `cancelled`, `diskWriteFailure`, `diskSpaceInsufficient`, `retriesExhausted` | **No** | **No** | Local/lifecycle errors; release in-flight slot only |

Reuses the existing `TransferFailureReason` enum from `lib/models/transfer_failure_reason.dart` — zero duplication or conflict with Phase 10's UCB1 `TransferFailureKind`.

### Bounded Exponential Cooldown (never permanent)
- Base `cooldownDuration = 10s`, capped at `maxCooldownDuration = 60s`.
- Repeated cooldowns scale `10s -> 20s -> 40s -> 60s (cap)`.
- Any successful transfer resets both `consecutiveFailures = 0` and `cooldownCount = 0`.
- Added `isInCooldown(peerId)` and `remainingCooldown(peerId)` helpers.

### `TransferEngine` Wiring
- Forwarded the already-available `failureReason` into `_concurrencyManager.markRequestFailure(sourcePeerId, failureReason: failureReason);` at `lib/transfer/transfer_engine.dart:417-420`.

---

## 3. Known Limitations

- `TransferEngine` still constructs `PeerConcurrencyManager()` with default `maxConcurrency = 8` rather than coupling it to `concurrentWorkers` (workers naturally bound total global in-flight requests).
- On-device multi-peer congestion benchmarks remain pending physical hardware testbed execution.
- Uncommitted `[DEVICE_IDENTITY]` instrumentation, `docs/DEVICE_NAME_PROPAGATION_DIAGNOSTIC.md`, `installed-fluxshare.apk`, and generated plugin registrants remain preserved and unstaged.

---

## 4. Validation Results

- `dart format`: clean on `lib/transfer/peer_concurrency_manager.dart` and `test/peer_concurrency_test.dart`.
- Focused tests (`test/peer_concurrency_test.dart`, `test/p2p_transfer_engine_integration_test.dart`, `test/ucb1_adaptive_scheduler_test.dart`): **26 / 26 passed**.
- Full Flutter test suite (`flutter test --no-pub --reporter compact`, 52 files): **364 / 364 passed**.
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **69 infos** (70 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`11.7s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`19.7s`).
- `pubspec.lock`: **unchanged**.
