# FluxShare — Phase 15: Release Performance Benchmark Report

**Date:** 2026-12-29  
**Branch:** `feature/release-performance-benchmarks`  
**Base Commit:** `4d007a622107e8ce4c22e627adb60264caac8de6` (`feature/live-session-recovery`)  
**Measurement Mode:** **Dart VM loopback benchmarks** (`flutter test`) exercising the real `TransferEngine` pipeline — **NOT** physical-device Wi-Fi/LAN Release measurements.

---

## 1. Environment

| Field | Value |
|---|---|
| Machine | ASUSTeK ASUS TUF Gaming F15 (`FX506HF`) |
| RAM | 15.7 GB |
| OS | Windows (PowerShell 5.1) |
| Flutter | 3.32.4 (stable, revision `6fba2447e9`) |
| Dart | 3.8.1 (DevTools 2.45.1) |
| Payload | Deterministic seeded 4 MB (`Random(20261229)`), 256 KB chunks (16 chunks), 4 workers |
| Repetitions | 5 measured runs per cell (after 1 excluded warm-up run) |
| Integrity | 100% of reported runs passed whole-file SHA-256 verification (45 / 45) |

---

## 2. Production Code Paths Exercised

Every benchmark run drives the **real** transfer stack over loopback `HttpServer` sockets:
- `TransferEngine` (scheduling, workers, retry handling, host-disconnection recovery)
- `RoundRobinScheduler` / `UCB1AdaptiveScheduler` (Stationary vs. Phase 10 Discounted)
- `PeerConcurrencyManager` (Phase 11 AIMD + bounded exponential cooldown)
- `ReservationManager` (atomic chunk reservations)
- `ChunkDownloader` (HTTP chunk download + per-chunk SHA-256 verification)
- `ChunkWriterSession` (Phase 12 periodic flush every 8 chunks + final close flush)
- 3-tier completion gate (exists → exact size → whole-file SHA-256)

**Architecture note:** `TransferEngine` constructs `PeerConcurrencyManager()` internally without a constructor injection parameter. To avoid refactoring production architecture solely for benchmark convenience, all three configs ran under the production AIMD policy (so separate fixed-concurrency Config A/B runs remain deferred).

---

## 3. Measured Loopback Results (4 MB, 16 Chunks, 5 Reps, VM Mode)

| Profile (per-peer chunk delay) | Scheduler Config | Peers | Median (ms) | Min–Max (ms) | Median MB/s |
|---|---|---:|---:|---:|---:|
| `balanced_3p` (`[8, 8, 8] ms`) | `RoundRobin` | 3 | 448.0 | 429–510 | 8.92 |
| `balanced_3p` (`[8, 8, 8] ms`) | `UCB1_Stationary` | 3 | 459.0 | 404–472 | 8.70 |
| `balanced_3p` (`[8, 8, 8] ms`) | `UCB1_Discounted` (Phase 10) | 3 | 448.0 | 408–468 | 8.92 |
| `straggler_3p` (`[4, 4, 45] ms`) | `RoundRobin` | 3 | **592.0** | 485–632 | **6.75** |
| `straggler_3p` (`[4, 4, 45] ms`) | `UCB1_Stationary` | 3 | 938.0 | 869–964 | 4.26 |
| `straggler_3p` (`[4, 4, 45] ms`) | `UCB1_Discounted` (Phase 10) | 3 | 796.0 | 740–851 | 5.02 |
| `uneven_5p` (`[3, 6, 12, 20, 40] ms`) | `RoundRobin` | 5 | 500.0 | 464–654 | 7.99 |
| `uneven_5p` (`[3, 6, 12, 20, 40] ms`) | `UCB1_Stationary` | 5 | 485.0 | 437–512 | 8.24 |
| `uneven_5p` (`[3, 6, 12, 20, 40] ms`) | **`UCB1_Discounted` (Phase 10)** | 5 | **405.0** | **399–409** | **9.87** |

### Honest Analysis
- **`uneven_5p`:** Phase 10 `UCB1_Discounted` outperformed both `RoundRobin` (**+23.5%**) and `UCB1_Stationary` (**+19.8%**) with the lowest variance (**10 ms spread** across 5 runs).
- **`balanced_3p`:** All three schedulers performed identically within noise (`448–459 ms`).
- **`straggler_3p` (16 chunks):** Both UCB1 variants were **slower** than `RoundRobin` (`592 ms`) over this short 16-chunk transfer because mandatory exploration trials hit the 45 ms peer while AIMD ramped fast peers gradually. However, `UCB1_Discounted` (`796 ms`) still beat `UCB1_Stationary` (`938 ms`) by **15.1%**.

---

## 4. Reproducibility Commands

```powershell
# Routine deterministic loopback benchmarks (5 reps, 4 MB, SHA-256 verified)
flutter test --no-pub --reporter compact test/release_performance_benchmark_test.dart

# Release builds
flutter build apk --release --no-pub
flutter build windows --release --no-pub
```

---

## 5. Physical-Device Benchmark Procedure (PENDING HARDWARE EXECUTION)

1. Build Release binaries: `flutter build apk --release --no-pub` and `flutter build windows --release --no-pub`.
2. Connect Android + Windows to the same 5 GHz local Wi-Fi network (record RSSI / link speed).
3. Prepare deterministic files: `10 MB`, `100 MB`, and `500 MB` with precomputed SHA-256 digests.
4. For each direction (`Android → Windows`, `Windows → Android`, and `3-device cooperative` when available):
   - Select scheduler in Settings (`RoundRobin` vs `UCB1 Adaptive`).
   - Run 1 warm-up transfer + 5 measured transfers.
   - Record elapsed time, MB/s, retry count, and whole-file SHA-256 verification.
5. Report median, min, max, and spread per configuration. Never mix loopback VM numbers with physical LAN measurements.

---

## 6. Validation Results

- `dart format`: clean on `test/release_performance_benchmark_test.dart`.
- Focused benchmark tests (`test/release_performance_benchmark_test.dart`): **2 / 2 passed** (45 / 45 SHA-256-verified transfers).
- Full Flutter test suite (`flutter test --no-pub --reporter compact --concurrency=1`, 56 files): **381 / 381 passed** (exit code `0`, `02:02`).
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **69 infos** (70 issues total).
- `flutter build apk --release --no-pub`: **Succeeded** (`app-release.apk`, 22.8 MB, `114.1s`).
- `flutter build windows --release --no-pub`: **Succeeded** (`build\windows\x64\runner\Release\fluxshare.exe`, `46.1s`).
- `pubspec.lock`: **unchanged**.
