# FluxShare — Phase 0 Complete Project Audit

**Audit Date:** 2026-12-29  
**Audit Branch:** `docs/fluxshare-project-audit`  
**Base Branch:** `clone` (`0f8a3c0`)  
**Flutter / Dart Environment:** Flutter `3.32.4` (stable), Dart `3.8.1`, DevTools `2.45.1`

---

## 1. Executive Summary & Git Baseline

FluxShare is an existing offline, local-network, peer-to-peer (P2P) file distribution application written in Flutter/Dart. This Phase 0 audit inspects the actual repository state, architecture, scheduler integration, cross-platform compatibility, networking protocol, and documentation accuracy **without modifying production code**.

### Git Repository State Observed

- **Protected / Existing Branches:** `master` and `clone` (both at initial commit `0f8a3c0`: `feat: initialize Flux Share Android and iOS project structure and core P2P transfer modules`).
- **Expected Branches Absent:** `main` and `dev` do not exist in this local repository; no Git remote is configured.
- **Audit Branch Created:** `docs/fluxshare-project-audit` branched cleanly from `clone` with zero modifications to `master` or `clone`.

---

## 2. Repository & Platform Inventory

| Area | Status | Evidence |
|---|---|---|
| **Package manifest** | Active | `pubspec.yaml` (`fluxshare` `1.0.0+1`, Dart `>=3.0.0 <4.0.0`) |
| **Core dependencies** | Verified | `flutter_riverpod`, `shelf`, `shelf_router`, `shelf_web_socket`, `web_socket_channel`, `crypto`, `path_provider`, `device_info_plus`, `network_info_plus`, `permission_handler`, `file_picker`, `http`, `uuid` |
| **Platform runner dirs** | Mobile only | `android/` (present), `ios/` (present), **`windows/` (missing)**, **`linux/` (missing)**, **`macos/` (missing)**, `web/` (missing) |
| **Legacy prototype** | Present | `app/` (older Android Compose prototype with root `build.gradle.kts`, `settings.gradle.kts`, `gradle/`) coexists with Flutter's `android/` |
| **Test suite** | 43 files | `test/*_test.dart` (43 unit and integration test files) |
| **Documentation** | Mixed / Drift | `README.md` is still the default Flutter template. Prior docs: `docs/IMPLEMENTATION_AUDIT.md`, `docs/POST_IMPLEMENTATION_VALIDATION.md`, `docs/EXPERIMENTAL_EVALUATION.md` |

> **Verification Note:** `flutter analyze --no-pub` could not resolve packages in this environment because `.dart_tool/package_config.json` has not been generated yet (running `flutter pub get` was intentionally avoided on this docs-only branch). Baseline `flutter pub get`, `flutter analyze`, and `flutter test` execution should be the first step of `test/android-baseline`.

---

## 3. Current Architecture & Module Inventory

```text
lib/
├── main.dart                     # Application entrypoint
├── app/                          # app.dart, theme.dart (Material 3 monochrome UI)
├── screens/                      # 14 screen files (home, send, receive, transfers, progress, details, history, settings, about, ai_assistant, etc.)
├── widgets/                      # 10 reusable UI components incl. live_swarm_visualization.dart
├── models/                       # app_settings, batch_manifest, chunk, connected_receiver, device, file_info, manifest, peer, receiver_progress, transfer, transfer_failure_reason
├── discovery/                    # discovery_packet.dart, discovery_service.dart (singleton UDP port 8888)
├── network/                      # local_server.dart (Shelf HTTP + WS), http_client.dart, websocket_service.dart, network_utils.dart, multicast_lock_service.dart
├── peer/                         # peer_manager.dart, peer_repository.dart
├── room/                         # room_manager.dart
├── file/                         # chunk_manager.dart, chunk_persistence_manager.dart, file_hasher.dart, file_picker_service.dart, filename_sanitizer.dart, manifest_cache.dart, manifest_service.dart, session_manifest_cache.dart
├── scheduler/                    # chunk_scheduler.dart, round_robin_scheduler.dart, sequential_priority_scheduler.dart, ucb1_adaptive_scheduler.dart
├── transfer/                     # transfer_engine.dart, batch_transfer_coordinator.dart, transfer_session_manager.dart, transfer_worker.dart, chunk_downloader.dart, chunk_uploader.dart, peer_concurrency_manager.dart, reservation_manager.dart, transfer_metrics_calculator.dart
├── metrics/                      # metrics_collector.dart, metrics_models.dart
├── repositories/                 # device_repository.dart, transfer_repository.dart
├── services/                     # background_transfer_service.dart, managed_temporary_file_service.dart, storage_diagnostics_service.dart, storage_path_service.dart
├── ai/                           # Isolated local heuristic helpers (file_classifier, smart_search, smart_summary, smart_organizer, failure_detector, transfer_optimizer, ai_config, ai_models, ai_provider, ai_service, ai_tools)
└── mock/                         # mock_data.dart and mock repositories
```

---

## 4. Existing Working Foundations (Source-Verified)

- **Chunked P2P Transfer Engine (`lib/transfer/transfer_engine.dart`):**
  - Orchestrates concurrent `TransferWorker` instances sharing a pooled `ChunkDownloader`.
  - Uses `ReservationManager` to atomically lease chunks and prevent duplicate downloads.
  - Uses `ChunkWriterSession` to preallocate destination files and serialize offset writes.
  - Performs 3-tier completion verification (`exists`, exact `fileSize`, whole-file SHA-256 via `FileHasher.computeFileSha256`).
  - Saves and restores verified chunk checkpoints via `ChunkPersistenceManager`.
  - Immediately exposes verified chunks for cooperative peer forwarding via `localServer.markChunkAvailable(chunkId, fileId: manifest.fileId)` and broadcasts `CHUNK_AVAILABLE` via `webSocketService`.
  - Bounds chunk retries at `failures >= 5` and immediately aborts on non-transient `TransferFailureReason` errors.
- **AIMD Transport Congestion Control (`lib/transfer/peer_concurrency_manager.dart`):**
  - Per-peer in-flight limit initialized to `2` (`minConcurrency = 1`, `maxConcurrency = 8`).
  - Additive Increase: `+1` after 2 consecutive chunk successes.
  - Multiplicative Decrease: `max(minConcurrency, allowedConcurrency ~/ 2)` on failure.
  - Cooldown: `10s` after `3` consecutive failures.
- **UDP Discovery (`lib/discovery/discovery_service.dart`):**
  - Singleton binding a single UDP socket on port `8888`.
  - Already sets `reusePort: !Platform.isWindows` for Windows socket compatibility.
  - Uses `NetworkUtils.getDiscoveryTargets()` covering subnet broadcast, gateway/hotspot host unicast (`.1`), global broadcast (`255.255.255.255`), default Android/iOS hotspot gateways (`192.168.43.1`, `172.20.10.1`), and known active peer IPs.
- **Local HTTP & WebSocket Server (`lib/network/local_server.dart`):**
  - Shelf server on `0.0.0.0` exposing HTTP and `/ws` control channels.
  - Tracks per-file verified chunks (`_verifiedChunksByFile`) and connected receivers.
- **Batch Transfers (`lib/transfer/batch_transfer_coordinator.dart`):**
  - Coordinates multi-file transfers reusing `TransferEngine` per file with byte-weighted progress tracking.
- **Runtime Settings (`lib/models/app_settings.dart`):**
  - Persists `deviceName`, `autoAccept`, `maxParallelConnections`, `showNotifications`, `customDownloadPath`, and `schedulerMode` to `fluxshare_app_settings.json`.

---

## 5. Scheduler Integration Audit

### Findings

1. **Production default is `RoundRobinScheduler`.**
   - `lib/models/app_settings.dart:25`: `String _schedulerMode = 'round-robin';`
   - `lib/transfer/transfer_engine.dart:109`: defaults to `RoundRobinScheduler()` when `scheduler` is omitted.
   - `lib/transfer/batch_transfer_coordinator.dart:130`: defaults to `RoundRobinScheduler()` when `scheduler` is omitted.
2. **UCB1 IS wired into the production receive flow.**
   - `lib/models/app_settings.dart:94-104`: `createConfiguredScheduler()` instantiates `SequentialPriorityScheduler`, `UCB1AdaptiveScheduler`, or `RoundRobinScheduler`.
   - `lib/screens/receive_file/receive_file_screen.dart:669` passes `scheduler: settings.createConfiguredScheduler()`.
3. **Feedback loop IS connected.**
   - On chunk success (`lib/transfer/transfer_engine.dart:318-324`): calls `scheduler.recordTransferResult(...)` with exact `bytesTransferred` and per-chunk `chunkDuration`.
   - On chunk failure (`lib/transfer/transfer_engine.dart:405-412`): calls `scheduler.recordTransferResult(..., success: false, bytesTransferred: 0, duration: Duration.zero, errorMessage: reason)`.
4. **Confirmed gaps in `UCB1AdaptiveScheduler` (`lib/scheduler/ucb1_adaptive_scheduler.dart`):**
   - **No cross-session persistence:** `_stats` is strictly in-memory per scheduler instance; `createConfiguredScheduler()` creates a fresh instance each transfer.
   - **Uniform failure handling:** Every failure records the same `failurePenalty = 0.0` with `duration: Duration.zero` and increments `observations` identically to a successful trial. Timeouts, transient drops, and hard disconnects are not distinguished.
   - **Fixed normalization ceiling:** `referenceThroughputMbPerSec = 40.0` is hard-coded; slower networks (e.g., 2.4 GHz Wi-Fi or hotspot) compress all rewards into a small band near `0.0`, increasing exploration dominance.
   - **No tie-breaking / starvation guard documented:** Unseen peers return `double.infinity`, which guarantees initial exploration, but mid-transfer late-joining peers always preempt experienced peers regardless of remaining chunks.
5. **Three-way documentation contradiction on UCB1 exploration constant `c`:**
   - Actual source (`lib/scheduler/ucb1_adaptive_scheduler.dart:30`): `explorationConstant = 1.41421356` (`sqrt(2)`).
   - `docs/IMPLEMENTATION_AUDIT.md:109`: claims `c = 1.0`.
   - `docs/EXPERIMENTAL_EVALUATION.md:42`: claims `C = 2.0`.

---

## 6. Cross-Platform Compatibility Audit

### Classification of Platform-Specific Dependencies

| Component | Category | Files & Lines | Current Status / Gap |
|---|---|---|---|
| **Foreground Service & WakeLock** (`com.example.fluxshare/background_service`) | Android-specific | `android/.../MainActivity.kt:17`, `android/.../TransferForegroundService.kt`, `lib/services/background_transfer_service.dart:10-124` | Safely no-ops when `!Platform.isAndroid`, but coupled directly via `MethodChannel` without an adapter interface. |
| **MulticastLock & WifiLock** (`com.fluxshare/multicast_lock`) | Android-specific | `android/.../MainActivity.kt:18`, `lib/network/multicast_lock_service.dart:9-85` | Safely no-ops on non-Android. Note inconsistent channel prefix (`com.fluxshare/...` vs `com.example.fluxshare/...`). |
| **Storage Path & MediaScanner** | Android-specific | `lib/services/storage_path_service.dart:31-59, 92-99` | Uses `/storage/emulated/0/Download/FluxShare` and `MediaScannerConnection.scanFile` on Android; falls back to `getDownloadsDirectory()` / `getApplicationDocumentsDirectory()` on iOS & desktop. |
| **Available Disk Space (`StatFs`)** | Android-specific (Gap elsewhere) | `lib/services/storage_diagnostics_service.dart:61-72` | Returns `null` on non-Android, which **skips** the destination storage pre-check in `TransferEngine.start()` (`lib/transfer/transfer_engine.dart:164-171`). |
| **UDP Socket `reusePort`** | OS-specific (Handled) | `lib/discovery/discovery_service.dart:125, 334, 433` | Sets `reusePort: !Platform.isWindows` to avoid Windows bind failures. |
| **Platform Identity (`LocalServer`)** | Cross-platform bug | `lib/network/local_server.dart:35` | `Platform.isAndroid ? 'android' : (Platform.isIOS ? 'ios' : 'unknown')` — reports `'unknown'` on Windows, Linux, and macOS. |
| **`DevicePlatform` enum** | Cross-platform bug | `lib/models/device.dart:1-30` | Only defines `iPhone`, `Android`, `Windows` — **missing `Linux` and `macOS`**. `fromString()` defaults unrecognized values to `DevicePlatform.Android`. |
| **Desktop Flutter Runners** | Missing | Repository root | No `windows/`, `linux/`, or `macos/` directories exist yet. |
| **Core Transfer, Networking, Schedulers, Metrics** | Platform-independent | `lib/transfer/`, `lib/network/`, `lib/scheduler/`, `lib/metrics/` | Pure Dart (`dart:io`, Shelf, `web_socket_channel`, `crypto`). |

---

## 7. Network Protocol Audit

Messages extracted from `lib/network/local_server.dart` and `lib/network/websocket_service.dart`:

- **Server-emitted types:** `TRANSFER_START`, `TRANSFER_PROGRESS`, `CHUNK_AVAILABLE`, `PEER_JOINED`.
- **Client-emitted types:** `PEER_JOIN`, `HEARTBEAT`, `RECEIVER_JOINED`, `RECEIVER_READY`, `RECEIVER_FAILED`, `CHUNK_AVAILABLE`, `TRANSFER_COMPLETED`, `TRANSFER_PAUSED`, `TRANSFER_RESUMED`, `TRANSFER_CANCELLED`, `TRANSFER_PROGRESS`, `TRANSFER_FAILED`.

### Protocol Gaps Identified

1. **No explicit protocol version field** on control or discovery messages.
2. **Naming inconsistency:** server sends `PEER_JOINED` while client sends `PEER_JOIN` and `RECEIVER_JOINED`.
3. **No standalone `docs/NETWORK_PROTOCOL.md`** specifying schemas, payload validation, or error codes.
4. **No explicit session authentication / authorization token** documented for local-network peers joining a session.

---

## 8. Additional Technical Debt & Risks

1. **Legacy `app/` directory confusion:** Root contains an older Android Compose prototype (`app/`, `build.gradle.kts`, `settings.gradle.kts`, `gradle/`), which can confuse contributors and build tooling.
2. **Template `README.md`:** Still contains the default Flutter starter text and does not reflect FluxShare's architecture or usage.
3. **Outdated doc claims:** `docs/IMPLEMENTATION_AUDIT.md`, `docs/POST_IMPLEMENTATION_VALIDATION.md`, and `docs/EXPERIMENTAL_EVALUATION.md` disagree on `UCB1AdaptiveScheduler` constants and `PeerConcurrencyManager.maxConcurrency` (docs state `6`; source line 33 sets `maxConcurrency = 8`).
4. **Missing desktop storage space check:** Large transfers on Windows/Linux/macOS/iOS proceed without checking free disk space.
5. **No `main` or `dev` branch setup yet:** Current local repo only has `master` and `clone`.

---

## 9. Recommended Dependency-Aware Branch Sequence

| Order | Branch Name | Base | Scope | Dependencies |
|---|---|---|---|---|
| 1 | `docs/fluxshare-project-audit` | `clone` *(or `dev`)* | Phase 0 audit report (`docs/PROJECT_AUDIT.md`) | None *(this branch)* |
| 2 | `test/android-baseline` | `clone` / `dev` | Run `flutter pub get`, `flutter analyze`, full `flutter test` suite (43 files); fix baseline blockers if any | None |
| 3 | `refactor/platform-abstraction` | `clone` / `dev` | Add `DevicePlatform.Linux` & `DevicePlatform.macOS`, fix `LocalServer.platform`, introduce interfaces for platform identity, background execution, multicast lock, and storage diagnostics | None |
| 4 | `platform/windows-support` | `clone` / `dev` | Enable Flutter `windows/` runner, Windows storage/identity adapter, UDP/firewall verification docs | Depends on #3 |
| 5 | `platform/linux-support` | `clone` / `dev` | Enable Flutter `linux/` runner, Linux adapter & docs | Depends on #3 |
| 6 | `platform/macos-support` | `clone` / `dev` | Enable Flutter `macos/` runner, local network entitlements, macOS adapter & docs | Depends on #3 |
| 7 | `refactor/protocol-standardization` | `clone` / `dev` | Add protocol version field, standardize message schemas, document `docs/NETWORK_PROTOCOL.md` | None |
| 8 | `feature/adaptive-ucb1-scheduler` | `clone` / `dev` | Refine failure/timeout feedback, configurable/adaptive normalization, optional cross-session stats, and tests | None |
| 9 | `feature/host-disconnection-recovery` | `clone` / `dev` | Distributed manifest & peer recovery when original host disconnects | Recommended after #7 |
| 10 | `feature/late-joiner-recovery` | `clone` / `dev` | Ensure late-joining peers discover and pull chunks from surviving peers | Recommended after #7 |
| 11 | `security/local-network-hardening` | `clone` / `dev` | Audit and harden session join, input validation, path traversal checks, and rate limiting | None |
| 12 | `docs/project-documentation` | `clone` / `dev` | Replace template `README.md` and reconcile `docs/` with verified code | After key phases merge |
