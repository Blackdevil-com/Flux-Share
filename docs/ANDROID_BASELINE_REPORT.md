# FluxShare — Phase 1 Android Baseline Validation Report

**Date:** 2026-12-29  
**Branch:** `test/android-baseline`  
**Base Branch:** `clone` (`0f8a3c0`) — *`dev` does not exist yet; `master`, `clone`, and `docs/fluxshare-project-audit` were left untouched.*  
**Status:** Baseline Verified — Compilation, Static Analysis, and Automated Tests Passed (Runtime Android smoke test not executed: no emulator/device attached)

---

## 1. Environment Details

| Tool / Component | Version / Path |
|---|---|
| **Flutter** | `3.32.4` (channel stable, revision `6fba2447e9`) |
| **Dart** | `3.8.1` (DevTools `2.45.1`) |
| **Java / JDK** | Java `17.0.18` LTS (HotSpot 64-Bit Server VM) |
| **Gradle Wrapper** | `gradle-8.12-all.zip` |
| **Android Gradle Plugin** | `8.7.3` (`android/settings.gradle.kts`) |
| **Kotlin Gradle Plugin** | `2.1.0` (`android/settings.gradle.kts`) |
| **Android NDK** | `27.0.12077973` (`android/app/build.gradle.kts`) |
| **Android SDK (`sdk.dir`)** | `C:\AndroidSDK` |
| **Installed Android Platforms** | `android-33`, `android-34`, `android-35`, `android-36`, `android-37.0` |
| **Installed Build-Tools** | `30.0.3`, `33.0.1`, `34.0.0`, `35.0.0`, `36.0.0` |
| **Java Source / Target** | `JavaVersion.VERSION_11` |
| **Connected Devices** | Windows (desktop), Chrome (web), Edge (web) — **no Android device or emulator available** |

---

## 2. Dependency Setup (`flutter pub get`)

- **Command:** `flutter pub get`
- **Result:** Exit code `0` (`Got dependencies!`). Generated `.dart_tool/` (ignored by `.gitignore`).
- **`pubspec.lock` changes:** **None** (`git diff --stat` empty). No packages were upgraded or modified.
- **Note:** `54 packages have newer versions incompatible with dependency constraints` (expected; versions were intentionally left unchanged for baseline validation).

---

## 3. Static Analysis (`flutter analyze --no-pub`)

- **Duration:** `94.5s`
- **Total issues:** **66**
  - **Errors:** `0`
  - **Warnings:** `1`
  - **Infos:** `65`

### Classification

| Category | Count | Details |
|---|---|---|
| **Existing project issues** | `66` | 1 warning (`unused_import`: `package:fluxshare/services/managed_temporary_file_service.dart` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`) + 65 infos (`prefer_const_constructors`, `prefer_const_declarations`, `unawaited_futures`, `deprecated_member_use` for `.withOpacity()`, `constant_identifier_names` in `DevicePlatform` & `FileCategory`, `use_build_context_synchronously`, `avoid_print` in `test/manifest_performance_and_resilience_test.dart`, `unnecessary_import`) |
| **Dependency issues** | `0` | None |
| **Environment issues** | `0` | None |
| **Newly introduced issues** | `0` | No source files modified on this branch |

No warnings were suppressed and no production files were changed.

---

## 4. Automated Test Suite (`flutter test --no-pub --reporter compact`)

- **Test files:** `43` (`test/*_test.dart`)
- **Total tests executed:** **`274`**
- **Passed:** **`274`**
- **Failed:** **`0`**
- **Errors:** **`0`**
- **Duration:** `01:54`
- **Summary:** `All tests passed!`

*(Note: `test/two_layer_cache_large_file_benchmark_test.dart` generates and hashes a real 800 MB temp file, accounting for a significant portion of total runtime.)*

---

## 5. Android Build Verification (`flutter build apk --debug --no-pub`)

- **Command:** `flutter build apk --debug --no-pub`
- **Result:** **Succeeded** (exit code `0`)
- **Gradle duration:** `632.2s`
- **Output artifact:** `build\app\outputs\flutter-apk\app-debug.apk` (`95,093,931` bytes / ~90.7 MB)
- **Tooling notice:** Flutter warned that support for Android x86 targets will be removed in the next stable release after 3.27.
- **Runtime smoke test:** **Not executed** — `flutter devices` and `flutter emulators` confirmed no physical Android device or emulator is available on this workstation. Compilation is verified; runtime UI/network behavior on Android hardware remains pending.

---

## 6. Existing Feature Regression Test Coverage

Mapped across all 43 test files for the 14 required subsystems:

| Subsystem | Test File(s) Covering It | Assessment |
|---|---|---|
| **UDP peer discovery** | `discovery_packet_test.dart`, `hotspot_discovery_and_connection_test.dart`, `receiver_connection_and_http404_fix_test.dart`, `room_discovery_and_pin_join_regression_test.dart` | Covered |
| **HTTP server (`LocalServer`)** | `background_transfer_resilience_test.dart`, `batch_p2p_network_integration_test.dart`, `batch_transfer_coordinator_test.dart`, `batch_transfer_http404_and_lifecycle_test.dart`, `completion_loop_and_multireceiver_test.dart`, `hotspot_discovery_and_connection_test.dart`, `live_swarm_visualization_test.dart`, `p2p_transfer_engine_integration_test.dart`, `p2p_transfer_reliability_and_ui_test.dart`, `receiver_connection_and_http404_fix_test.dart`, `receiver_file_persistence_and_sync_test.dart`, `room_discovery_and_pin_join_regression_test.dart`, `sender_progress_and_cache_cleanup_test.dart`, `stale_manifest_session_lifecycle_test.dart`, `transfer_percentage_synchronization_test.dart` | Well covered |
| **WebSocket communication** | `p2p_transfer_reliability_and_ui_test.dart`, `receiver_connection_and_http404_fix_test.dart`, `receiver_file_persistence_and_sync_test.dart`, `websocket_service_test.dart` | Covered |
| **Room joining / PIN** | `background_transfer_resilience_test.dart`, `batch_transfer_http404_and_lifecycle_test.dart`, `completion_loop_and_multireceiver_test.dart`, `discovery_packet_test.dart`, `hotspot_discovery_and_connection_test.dart`, `large_file_and_ui_redesign_test.dart`, `receiver_file_persistence_and_sync_test.dart`, `room_discovery_and_pin_join_regression_test.dart`, `sender_progress_and_cache_cleanup_test.dart`, `send_file_screen_manifest_progress_test.dart`, `send_file_screen_performance_test.dart`, `stale_manifest_session_lifecycle_test.dart`, `transfer_percentage_synchronization_test.dart`, `two_layer_manifest_cache_test.dart` | Well covered |
| **Chunk downloading** | `p2p_transfer_reliability_and_ui_test.dart`, `receiver_connection_and_http404_fix_test.dart` | Covered |
| **Parallel transfers (`TransferEngine`)** | `batch_p2p_network_integration_test.dart`, `batch_transfer_http404_and_lifecycle_test.dart`, `live_swarm_visualization_test.dart`, `p2p_transfer_engine_integration_test.dart`, `receiver_file_persistence_and_sync_test.dart` | Covered |
| **Cooperative chunk forwarding** | `csv_export_test.dart`, `metrics_test.dart` *(metrics references only)* | **Gap:** no dedicated multi-peer forwarding integration test verifying a receiver serving downloaded chunks to another peer |
| **SHA-256 verification** | `transfer_integrity_test.dart` + 19 other test files | Well covered |
| **Checkpoint restoration** | `background_transfer_resilience_test.dart` | **Limited:** single file covers `ChunkPersistenceManager` |
| **Transfer resumption** | `ai_fallback_test.dart`, `background_transfer_resilience_test.dart`, `websocket_service_test.dart` | Covered (unit/resilience level) |
| **Batch transfers** | `background_transfer_resilience_test.dart`, `batch_p2p_network_integration_test.dart`, `batch_transfer_coordinator_test.dart`, `batch_transfer_http404_and_lifecycle_test.dart`, `receiver_connection_and_http404_fix_test.dart`, `receiver_file_persistence_and_sync_test.dart` | Well covered |
| **Late-joining receivers** | `p2p_transfer_reliability_and_ui_test.dart`, `sender_progress_and_cache_cleanup_test.dart` | **Limited:** verify multi-peer late-joiner recovery in Phase 5 |
| **Scheduler selection (`RoundRobin`, `SequentialPriority`, `UCB1`)** | `chunk_scheduler_test.dart`, `live_swarm_visualization_test.dart`, `p2p_transfer_engine_integration_test.dart`, `sequential_priority_scheduler_test.dart`, `ucb1_adaptive_scheduler_test.dart` | Covered |
| **AIMD concurrency (`PeerConcurrencyManager`)** | `peer_concurrency_test.dart` | Covered (unit level) |

---

## 7. Known Failures & Technical Limitations

- **Known test/build failures:** None (`0` analyze errors, `0/274` test failures, debug APK builds cleanly).
- **Android runtime limitation:** No physical Android device or emulator is attached, so on-device smoke testing (UDP discovery over Wi-Fi/hotspot, foreground service, multicast lock, storage permissions) was not performed.
- **Coverage gaps worth addressing in later phases:**
  1. Dedicated end-to-end multi-peer cooperative forwarding test (host -> peer A -> peer B).
  2. Expanded checkpoint corruption/restart resumption test.
  3. Dedicated late-joiner recovery test after host/peer disconnect.
- **Minor existing lint debt:** 1 unused import warning and 65 info-level lints (not fixed here to keep the baseline branch isolated).

---

## 8. Recommended Next Branch

**`refactor/platform-abstraction`** (Phase 2) — branched from your chosen integration baseline (`clone` or `dev`). Scope:
- Add `DevicePlatform.Linux` and `DevicePlatform.macOS` (and avoid defaulting unknown values to `Android`).
- Fix `LocalServer.platform` detection for Windows, Linux, and macOS.
- Introduce clean interfaces around platform-specific services (`BackgroundTransferService`, `MulticastLockService`, `StoragePathService`, `StorageDiagnosticsService`) while preserving existing Android and iOS behavior.
