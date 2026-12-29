# FluxShare — Ralph Loop Task Specification (PRD)

- **Active Target Branch:** `test/android-baseline`
- **Base Branch:** `clone` (`0f8a3c0`) *(update to `dev` once approved)*
- **Protected Branches:** `master`, `clone`, `docs/fluxshare-project-audit`
- **Max Iterations Per Session:** `8`
- **Session State:** `READY_FOR_APPROVAL` *(do not run autonomously until approved)*

> **Note:** Phase 1 baseline validation was already run manually on branch `test/android-baseline` (`3567afb`). This PRD formalizes the repeatable Ralph Loop task specification for `test/android-baseline` with explicit `TODO` statuses so autonomous execution never begins or marks tasks complete without actually running them inside a Ralph session.

---

## Status Legend

- `TODO` — Not yet executed in this Ralph session.
- `IN_PROGRESS` — Currently being executed (at most one task at a time).
- `BLOCKED` — Cannot proceed safely; reason documented in `progress.txt`.
- `DONE` — All acceptance criteria and required checks verified with exit code `0`.

---

## Tasks

### `BASE-001` — Verify Flutter, Dart, JDK, Gradle & Android SDK Environment
- **Status:** `TODO`
- **Description:** Inspect and record exact versions of Flutter, Dart, Java/JDK, Gradle wrapper, AGP, Kotlin, NDK, Android SDK platforms/build-tools, and connected devices/emulators.
- **Objective:** Ensure the local workstation can build and test the existing Android Flutter project reproducibly.
- **Files / Modules:** `android/gradle/wrapper/gradle-wrapper.properties`, `android/settings.gradle.kts`, `android/app/build.gradle.kts`, `android/local.properties` (read-only).
- **Dependencies:** None.
- **Acceptance Criteria:**
  - Exact versions recorded in `docs/ralph/progress.txt`.
  - Connected devices and emulators explicitly listed (or absence noted honestly).
  - No project or Gradle files modified.
- **Required Tests / Checks:**
  - `flutter --version`
  - `java -version`
  - `flutter devices`
  - `flutter emulators`

---

### `BASE-002` — Bootstrap Dependencies Without Upgrading Versions
- **Status:** `TODO`
- **Description:** Run `flutter pub get` to generate `.dart_tool/package_config.json` from the existing `pubspec.lock`.
- **Objective:** Make static analysis and automated tests runnable without altering dependency versions.
- **Files / Modules:** `pubspec.yaml`, `pubspec.lock` (read-only verification).
- **Dependencies:** `BASE-001`.
- **Acceptance Criteria:**
  - `flutter pub get` exits `0`.
  - `.dart_tool/package_config.json` exists.
  - `git diff pubspec.lock` is empty (no unintended upgrades).
- **Required Tests / Checks:**
  - `flutter pub get`
  - `git diff --stat pubspec.lock`

---

### `BASE-003` — Run Flutter Static Analysis & Classify Findings
- **Status:** `TODO`
- **Description:** Execute `flutter analyze --no-pub` and classify every error, warning, and info lint.
- **Objective:** Establish a zero-suppression static analysis baseline before Phase 2 refactoring.
- **Files / Modules:** Entire repository (`lib/`, `test/`). Read-only.
- **Dependencies:** `BASE-002`.
- **Acceptance Criteria:**
  - Exact counts of `error`, `warning`, and `info` recorded.
  - Findings classified as existing project, dependency, environment, or newly introduced.
  - No warnings suppressed and no production code modified.
- **Required Tests / Checks:**
  - `flutter analyze --no-pub`

---

### `BASE-004` — Execute Complete Automated Test Suite
- **Status:** `TODO`
- **Description:** Run all 43 test files in `test/` using `flutter test --no-pub --reporter compact`.
- **Objective:** Verify all existing unit, widget, and integration tests on the baseline branch.
- **Files / Modules:** `test/*_test.dart` (read-only unless a baseline failure requires documentation).
- **Dependencies:** `BASE-002`.
- **Acceptance Criteria:**
  - Total executed, passed, failed, and errored counts recorded.
  - Any failure includes test file, test name, error message, root cause, and whether pre-existing.
  - No production code modified to hide failures; no tests weakened or deleted.
- **Required Tests / Checks:**
  - `flutter test --no-pub --reporter compact`

---

### `BASE-005` — Verify Android Debug APK Build
- **Status:** `TODO`
- **Description:** Compile the Android debug APK using the existing Gradle configuration (`flutter build apk --debug --no-pub`).
- **Objective:** Confirm the Android project compiles cleanly without changing Gradle or native code.
- **Files / Modules:** `android/`, `build/app/outputs/flutter-apk/app-debug.apk` (output, gitignored).
- **Dependencies:** `BASE-002`, `BASE-004`.
- **Acceptance Criteria:**
  - Build exit status and duration recorded.
  - If successful, APK path and byte size recorded.
  - Runtime smoke test performed ONLY if an Android device/emulator is connected; otherwise explicitly recorded as not executed.
- **Required Tests / Checks:**
  - `flutter build apk --debug --no-pub`

---

### `BASE-006` — Review Existing Feature Regression Coverage
- **Status:** `TODO`
- **Description:** Map existing test files across UDP discovery, HTTP server, WebSocket, room joining, chunk downloading, parallel transfers, cooperative forwarding, SHA-256 verification, checkpoints, transfer resumption, batch transfers, late-joiners, scheduler selection, and AIMD concurrency.
- **Objective:** Identify missing or thin regression coverage before Phase 2–5 changes.
- **Files / Modules:** `test/*_test.dart` (read-only).
- **Dependencies:** `BASE-004`.
- **Acceptance Criteria:**
  - All 14 subsystems mapped to exact test files.
  - Coverage gaps (if any) documented clearly for future branches.
  - No new features implemented in this task.
- **Required Tests / Checks:**
  - Static inspection / search across `test/*_test.dart`.

---

### `BASE-007` — Generate & Verify Baseline Report
- **Status:** `TODO`
- **Description:** Write or verify `docs/ANDROID_BASELINE_REPORT.md` with all measured results, gaps, limitations, and the recommended next branch (`refactor/platform-abstraction`).
- **Objective:** Produce a reviewable, committed Phase 1 artifact before requesting human merge approval.
- **Files / Modules:** `docs/ANDROID_BASELINE_REPORT.md`, `docs/ralph/PRD.md`, `docs/ralph/progress.txt`.
- **Dependencies:** `BASE-001` through `BASE-006`.
- **Acceptance Criteria:**
  - Report contains verified outputs from all executed commands.
  - `git status` and `git diff` confirm no unrelated production changes.
  - Branch completion report generated and execution stops for human approval.
- **Required Tests / Checks:**
  - `git status`
  - `git diff --stat clone..HEAD`

---

## Out-of-Scope for This PRD

- Do NOT implement Windows, Linux, or macOS desktop support.
- Do NOT refactor platform abstractions.
- Do NOT modify `lib/transfer/` to mask test failures.
- Do NOT start another branch or merge automatically.
