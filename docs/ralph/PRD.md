# FluxShare — Ralph Loop Task Specification (PRD)

- **Active Target Branch:** `platform/windows-support`
- **Base Branch:** `refactor/platform-abstraction` (`a8d9c6b`)
- **Protected Branches:** `master`, `clone`, `docs/fluxshare-project-audit`, `test/android-baseline`, `docs/ralph-loop-integration`, `refactor/platform-abstraction`
- **Max Iterations Per Session:** `8`
- **Session State:** `COMPLETED_WITH_BLOCKED_PREREQUISITE`

---

## Status Legend

- `TODO` — Not yet executed in this Ralph session.
- `IN_PROGRESS` — Currently being executed (at most one task at a time).
- `BLOCKED` — Cannot proceed safely; reason documented in `progress.txt`.
- `DONE` — All acceptance criteria and required checks verified with exit code `0`.

---

## Completed Milestone — Phase 1: Android Baseline (`test/android-baseline` @ `3567afb`)

Verified by `docs/ANDROID_BASELINE_REPORT.md` (untouched on this branch):

| Task ID | Summary | Status | Evidence |
|---|---|---|---|
| `BASE-001` | Verify Flutter 3.32.4, Dart 3.8.1, JDK 17.0.18, Gradle 8.12, AGP 8.7.3, Kotlin 2.1.0, NDK 27, SDK platforms 33–37.0, devices | `DONE` | `3567afb` (`docs/ANDROID_BASELINE_REPORT.md` §1) |
| `BASE-002` | `flutter pub get` succeeded with zero `pubspec.lock` changes | `DONE` | `3567afb` (`docs/ANDROID_BASELINE_REPORT.md` §2) |
| `BASE-003` | `flutter analyze --no-pub`: 0 errors, 1 warning, 65 infos (all existing) | `DONE` | `3567afb` (`docs/ANDROID_BASELINE_REPORT.md` §3) |
| `BASE-004` | `flutter test --no-pub`: 274/274 passed across 43 test files | `DONE` | `3567afb` (`docs/ANDROID_BASELINE_REPORT.md` §4) |
| `BASE-005` | `flutter build apk --debug --no-pub` succeeded (95,093,931 bytes); runtime smoke test unavailable (no device/emulator) | `DONE` | `3567afb` (`docs/ANDROID_BASELINE_REPORT.md` §5) |
| `BASE-006` | Regression coverage mapped across all 14 core subsystems | `DONE` | `3567afb` (`docs/ANDROID_BASELINE_REPORT.md` §6) |
| `BASE-007` | `docs/ANDROID_BASELINE_REPORT.md` committed and verified | `DONE` | `3567afb` |

---

## Active Milestone — Phase 2: Platform Abstraction (`refactor/platform-abstraction`)

### `PLAT-001` — Device & Server Platform Identification
- **Status:** `DONE`
- **Description:** Extend `DevicePlatform` to cover `Android`, `iPhone`/`iOS`, `Windows`, `Linux`, `macOS`, and explicit `Unknown` (never silently defaulting unknown platforms to `Android`). Add a reusable platform-identity helper and wire it into `LocalServer.platform`.
- **Objective:** Accurate, backward-compatible cross-platform identification across all 5 target OSes without breaking existing Android/iOS serialized values.
- **Files / Modules:** `lib/platform/platform_info.dart` (new), `lib/models/device.dart`, `lib/network/local_server.dart`, `lib/widgets/device_list_item.dart`, `test/platform_abstraction_test.dart` (new).
- **Dependencies:** `BASE-007` (`DONE`).
- **Acceptance Criteria:**
  - `DevicePlatform` supports `iPhone`, `Android`, `Windows`, `Linux`, `macOS`, `Unknown`.
  - `DevicePlatform.fromString` preserves `'iphone'`, `'ios'`, `'android'`, `'windows'`, `'pc'` and maps `'linux'`, `'macos'`/`'darwin'`, and unknown strings explicitly (never defaulting unknown to `Android`).
  - `LocalServer.platform` reports `'android'`, `'ios'`, `'windows'`, `'linux'`, `'macos'`, or `'unknown'`.
  - All existing `DevicePlatform` callers compile cleanly with exhaustive switches.
- **Required Tests / Checks:**
  - Unit tests covering `DevicePlatform.fromString`, `displayName`, and `PlatformInfo`.
  - `dart format` + `flutter analyze --no-pub`.

---

### `PLAT-002` — Platform Capability Interfaces & Adapter Bundle
- **Status:** `DONE`
- **Description:** Introduce minimal, clean interfaces for platform-dependent capabilities: background transfer execution, multicast/Wi-Fi lock, storage path resolution, and storage diagnostics. Provide default runtime adapters that preserve exact Android behavior, keep iOS free of Android MethodChannel calls, and return explicit unsupported results on desktop/non-Android platforms.
- **Objective:** Decouple core business logic from direct `Platform.isAndroid` and `MethodChannel` calls without over-engineering or altering Android native code.
- **Files / Modules:** `lib/platform/platform_capabilities.dart` (new), `lib/platform/platform_adapters.dart` (new).
- **Dependencies:** `PLAT-001`.
- **Acceptance Criteria:**
  - Explicit capability result types distinguish `supported`, `unsupported`, and operational `failure`.
  - Android continues using its existing `com.example.fluxshare/background_service` and `com.fluxshare/multicast_lock` channels unchanged.
  - iOS and desktop platforms never invoke Android-specific `MethodChannel`s and never throw on unavailable mobile-only capabilities.
- **Required Tests / Checks:**
  - Unit tests with mock adapters verifying Android vs iOS vs desktop capability reporting.
  - `dart format` + `flutter analyze --no-pub`.

---

### `PLAT-003` — Wire Storage Abstraction & Explicit Unsupported Diagnostics
- **Status:** `DONE`
- **Description:** Delegate `StoragePathService` and `StorageDiagnosticsService` through the storage adapter interface while keeping all existing static APIs and `@visibleForTesting` hooks backward-compatible. Ensure unsupported available-space queries are reported explicitly via `StorageSpaceCheckResult` instead of silently returning `null`.
- **Objective:** Make storage resolution and disk-space checks testable, explicit, and ready for Windows/Linux/macOS implementations without silently masking missing platform capability.
- **Files / Modules:** `lib/services/storage_path_service.dart`, `lib/services/storage_diagnostics_service.dart`, `lib/transfer/transfer_engine.dart` (minimal read/check update only if needed to preserve behavior while logging unsupported check explicitly).
- **Dependencies:** `PLAT-002`.
- **Acceptance Criteria:**
  - Existing `StoragePathService.getReceivedFilesDirectory()`, `scanFile()`, `getAvailableStorageBytes()` and `StorageDiagnosticsService` APIs remain backward-compatible.
  - `checkAvailableStorage()` explicitly distinguishes `available(bytes)`, `unsupported(reason)`, and `error(message)`.
  - Unit tests cover mock storage resolution, permission/directory failure, and unsupported diagnostics.
- **Required Tests / Checks:**
  - `flutter test test/platform_abstraction_test.dart --no-pub`
  - `dart format` + `flutter analyze --no-pub`.

---

### `PLAT-004` — Wire Background & Multicast Lock Services Through Adapters
- **Status:** `DONE`
- **Description:** Delegate `BackgroundTransferService` and `MulticastLockService` through the platform capability adapters while preserving all existing public methods, reference counting, throttling, and `@visibleForTesting` hooks.
- **Objective:** Isolate mobile-only MethodChannel usage behind clean adapters and distinguish unsupported capabilities from native failures.
- **Files / Modules:** `lib/services/background_transfer_service.dart`, `lib/network/multicast_lock_service.dart`.
- **Dependencies:** `PLAT-002`.
- **Acceptance Criteria:**
  - Existing public APIs preserved verbatim for callers.
  - `isSupported` / capability status exposed clearly without breaking callers.
  - Android behavior identical to baseline.
  - Unit tests cover mock adapter success, unsupported platform, and failure handling.
- **Required Tests / Checks:**
  - `flutter test test/platform_abstraction_test.dart --no-pub`
  - `dart format` + `flutter analyze --no-pub`.

---

### `PLAT-005` — Full Regression Validation & Android Debug Build
- **Status:** `DONE`
- **Description:** Run `dart format --output=none --set-exit-if-changed` on modified Dart files, `flutter analyze --no-pub`, the complete `flutter test --no-pub` suite, and `flutter build apk --debug --no-pub`.
- **Objective:** Verify zero regressions across discovery, HTTP, WebSocket, transfers, SHA-256, checkpoints, batch transfers, schedulers, AIMD concurrency, and Android compilation.
- **Files / Modules:** Entire repository (verification only).
- **Dependencies:** `PLAT-001` through `PLAT-004`.
- **Acceptance Criteria:**
  - `flutter analyze --no-pub` has `0` errors and no newly introduced warnings.
  - All existing 274 tests + all new platform abstraction tests pass (`0` failures).
  - `flutter build apk --debug --no-pub` exits `0`.
  - No `pubspec.lock` modifications.
- **Required Tests / Checks:**
  - `flutter analyze --no-pub`
  - `flutter test --no-pub --reporter compact`
  - `flutter build apk --debug --no-pub`

---

### `PLAT-006` — Write Phase 2 Report & Commit Isolated Branch
- **Status:** `DONE`
- **Description:** Create `docs/PLATFORM_ABSTRACTION_REPORT.md`, update `docs/ralph/progress.txt` and `docs/ralph/PRD.md`, review complete Git diff against `test/android-baseline`, and commit only Phase 2 files on `refactor/platform-abstraction`.
- **Objective:** Deliver a clean, reviewable Phase 2 branch ready for human inspection.
- **Files / Modules:** `docs/PLATFORM_ABSTRACTION_REPORT.md`, `docs/ralph/PRD.md`, `docs/ralph/progress.txt`.
- **Dependencies:** `PLAT-005`.
- **Acceptance Criteria:**
  - Report documents architecture findings, new interfaces, capability matrix, files changed, tests added, validation results, Android regression status, known limitations, and remaining desktop work.
  - Protected branches (`master`, `clone`, `docs/fluxshare-project-audit`, `test/android-baseline`, `docs/ralph-loop-integration`) are untouched.
  - Branch completion report generated and execution stops for approval.
- **Required Tests / Checks:**
  - `git status`
  - `git diff --stat test/android-baseline..HEAD`

---

## Out-of-Scope for Phase 2

- Windows, Linux, or macOS Flutter runner directories or packaging.
- UI redesign, cloud sync, AI/chatbot changes, or blockchain.
- Unrelated performance optimizations or transfer-engine rewrites.
- Dependency upgrades.
- Automatic merges or starting Phase 3.
