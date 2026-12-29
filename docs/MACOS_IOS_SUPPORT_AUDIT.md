# FluxShare Phase 6 — macOS & iOS Support Readiness Audit

**Date:** 2026-12-29  
**Branch:** `feature/linux-desktop-support` (`60e2969`, clean)  
**Mode:** Read-only audit — no `macos/` runner generated, no `ios/` files modified, no production code or dependencies changed, nothing committed or pushed.

---

## 1. Git Verification Results

- **Current branch:** `feature/linux-desktop-support` (up to date with `origin/feature/linux-desktop-support` at `60e2969`).
- **Phase 5 Linux support:** Preserved and clean.
- **Working tree:** Clean before creating this audit report.
- **Protected branches untouched:** `master`, `clone`, `origin/main` (`aa22577`), and all prior feature branches.

---

## 2. Architecture Compatibility & Reusable Components

| Module / Component | macOS | iOS | Notes |
|---|---|---|---|
| `lib/platform/platform_info.dart` | **Reuse unchanged** | **Reuse unchanged** | Already returns `'macos'` (`DevicePlatform.macOS`) and `'ios'` (`DevicePlatform.iPhone`). |
| `lib/platform/platform_capabilities.dart` | **Reuse unchanged** | **Reuse unchanged** | Typed `CapabilityResult<T>` & 4 adapter interfaces. |
| `lib/platform/platform_adapters.dart` | **Add Apple diagnostics adapter** | **Add Apple diagnostics adapter** | Already returns `UnsupportedBackgroundExecutionAdapter` & `UnsupportedNetworkLockAdapter` (zero Android MethodChannel calls). |
| `lib/protocol/protocol_constants.dart` | **Reuse unchanged** | **Reuse unchanged** | Pure Dart Protocol v1. |
| `lib/network/local_server.dart` | **Reuse unchanged** | **Reuse unchanged** | Shelf HTTP/WS on `InternetAddress.anyIPv4` with ephemeral fallback. |
| `lib/network/network_utils.dart` | **Reuse unchanged** | **Reuse unchanged** | Already handles Apple `en*`, `utun*`, `awdl*`? *(note: check `awdl0` / `llw0` exclusion in implementation phase!)* and iOS hotspot `172.20.10.x` bonus (`+25`). |
| `lib/discovery/discovery_service.dart` | **Reuse unchanged** | **Reuse unchanged** | UDP `8888` (`reuseAddress: true`, `reusePort: true`). |
| `lib/transfer/*` & `lib/scheduler/*` | **Reuse unchanged** | **Reuse unchanged** | Pure Dart chunk streaming, SHA-256, AIMD, RoundRobin/UCB1/SequentialPriority. |
| `lib/services/storage_path_service.dart` | **Reuse unchanged** | **Reuse unchanged** | Uses `path_provider_foundation` (`Downloads` / `Documents`). |
| `ios/Runner/Info.plist` | N/A | **Already configured** | Contains `NSLocalNetworkUsageDescription`, `NSBonjourServices` (`_fluxshare._tcp`, `_fluxshare._udp`), `UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`. |
| `ios/Podfile` | N/A | **Missing** | Generated on macOS via `flutter build ios` / `pod install`. |
| `macos/` runner | **Missing** | N/A | Must be generated with `flutter create --platforms=macos .` (on macOS or separate branch). |

---

## 3. Plugin Compatibility Matrix (`.flutter-plugins-dependencies`)

| Package | Version | macOS | iOS | Notes |
|---|---|---|---|---|
| `device_info_plus` | `10.1.2` | **Yes** | **Yes** | Supported via Darwin plugin |
| `file_picker` | `8.0.7` | **Yes** | **Yes** | Uses `NSOpenPanel` (macOS) / `UIDocumentPickerViewController` (iOS) |
| `network_info_plus` | `5.0.3` | **Yes** | **Yes** | Supported via Apple frameworks |
| `path_provider` (`path_provider_foundation`) | `2.1.5` (`2.4.2`) | **Yes** | **Yes** | Darwin `NSFileManager` paths |
| `permission_handler` (`permission_handler_apple`) | `11.4.0` | **No macOS impl** | **Yes** | **0 call sites in `lib/`** — safe on both platforms today |
| Pure Dart (`shelf`, `web_socket_channel`, `crypto`, `http`, `uuid`, `flutter_riverpod`) | — | **Yes** | **Yes** | Platform-independent |

---

## 4. Networking Restrictions & Blockers (Apple-Specific)

1. **iOS Local Network Privacy (iOS 14+):**
   - `NSLocalNetworkUsageDescription` and `NSBonjourServices` are **already present** in `ios/Runner/Info.plist`.
   - **Important blocker for UDP broadcast:** Sending/receiving raw UDP broadcast (`255.255.255.255` / `.255`) on physical iOS 14+ devices requires Apple's **Multicast Networking Entitlement** (`com.apple.developer.networking.multicast`), which must be requested/approved in the Apple Developer account for distribution builds. Direct IP and unicast LAN HTTP/WS work without it once the user taps *Allow* on the Local Network prompt.
2. **iOS Background Execution & Suspension:**
   - iOS aggressively suspends backgrounded apps, pausing `LocalServer` and terminating sockets. Transfers must be treated as **foreground-active** on iOS (consistent with `BackgroundExecutionAdapter.isSupported == false`).
3. **macOS App Sandbox & Firewall:**
   - Must add entitlements in `macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements`:
     - `com.apple.security.network.server` (incoming HTTP/WS/UDP)
     - `com.apple.security.network.client` (outgoing HTTP/WS/UDP)
     - `com.apple.security.files.user-selected.read-write` (`file_picker`)
     - `com.apple.security.files.downloads.read-write` (`~/Downloads/FluxShare`)
   - Add `NSLocalNetworkUsageDescription` to `macos/Runner/Info.plist`.
4. **Apple Virtual / Peer-to-Peer Interface Names (`NetworkUtils`):**
   - Check/exclude macOS/iOS AirDrop & low-latency Wi-Fi interfaces (`awdl0`, `llw0`, `anpi*`, `bridge*`) so `getLocalIpAddress()` always picks the active Wi-Fi/Ethernet interface (`en0`, `en1`).

---

## 5. Storage & Permission Findings

- **macOS `df` flag incompatibility (CRITICAL):** GNU Linux uses `df -B1 -P`, whereas **macOS BSD `df` does NOT support `-B1`**. A future `MacosStorageDiagnosticsAdapter` (or BSD-aware parser) should use **`df -k -P "<path>"`** (1024-byte blocks, multiplied by `1024`) — or native Swift `URLResourceKey.volumeAvailableCapacityForImportantUsageKey` on macOS/iOS.
- **iOS storage diagnostics:** iOS cannot spawn `Process.run('df')` inside the app sandbox; free disk space requires a small native Swift `MethodChannel` (`FileManager` / `URLResourceKey`) or staying explicitly `unsupported` until implemented on a Mac.
- **iOS Files app integration:** Already enabled via `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` in `ios/Runner/Info.plist`.
- **macOS security-scoped bookmarks:** `file_picker` returns readable paths while the session is open; persistent cross-restart access to user-picked folders outside `Downloads` requires security-scoped bookmarks if ever added.

---

## 6. Cross-Platform Transfer Compatibility Matrix

| Pair | Architecture Status | Runtime Status | Key Apple Consideration |
|---|---|---|---|
| **macOS ↔ Android** | Compatible (Protocol v1) | **Unverified** | macOS sandbox entitlements + firewall prompt |
| **macOS ↔ Windows** | Compatible (Protocol v1) | **Unverified** | macOS `en0` selection + Windows Private firewall |
| **macOS ↔ Linux** | Compatible (Protocol v1) | **Unverified** | Both unverified natively on target OSes |
| **iOS ↔ Android** | Compatible (Protocol v1) | **Unverified** | iOS Local Network Privacy + Multicast entitlement for UDP broadcast |
| **iOS ↔ Windows** | Compatible (Protocol v1) | **Unverified** | Foreground-only on iOS; Direct IP works without multicast entitlement |
| **iOS ↔ Linux** | Compatible (Protocol v1) | **Unverified** | Same as above |
| **iOS ↔ macOS** | Compatible (Protocol v1) | **Unverified** | `awdl0`/`llw0` exclusion recommended |

---

## 7. Recommended Implementation Sequence

1. **Branch `feature/macos-ios-support` (based on `origin/main` after Phase 5 merges).**
2. Add Apple virtual/AWDL interface exclusions (`awdl`, `llw`, `anpi`, `bridge`) in `NetworkUtils` + unit tests *(runnable on Windows)*.
3. Add `MacosStorageDiagnosticsAdapter` using BSD **`df -k -P`** (with injectable `ProcessRunner` + unit tests — runnable on Windows).
4. Generate `macos/` runner (`flutter create --platforms=macos . --no-pub`) and configure sandbox entitlements + `NSLocalNetworkUsageDescription` (preserve `android/`, `ios/`, `windows/`, `linux/`, `.metadata`).
5. On a **Mac with Xcode**: generate `ios/Podfile`, run `pod install`, build `flutter build macos --debug` and `flutter build ios --no-codesign`, and test physical **macOS ↔ Android/Windows** and **iOS ↔ Android/Windows** transfers.

---

## 8. Tests Requiring an Actual Mac or iOS Device

- `flutter build macos --debug` and macOS window launch/resize/sandbox checks.
- `flutter build ios --debug` / `pod install` and physical iPhone Local Network Privacy prompt.
- Verification of `com.apple.developer.networking.multicast` entitlement for UDP PIN discovery on iOS 14+.
- Real LAN transfers across all 7 Apple combinations listed in Section 6.
- Optional native iOS Swift `MethodChannel` for free disk-space diagnostics.

---

## 9. Phase 6 Implementation Summary & Validation Results

### Implemented Changes (`feature/macos-ios-support`)

- **macOS Runner (`macos/`):** Generated via `flutter create --platforms=macos . --no-pub`; removed template `test/widget_test.dart`; preserved `android`, `windows`, and `linux` alongside `macos` in `.metadata`.
  - `macos/Runner/Configs/AppInfo.xcconfig`: set `PRODUCT_NAME = FluxShare`.
  - `macos/Runner/Info.plist`: added `NSLocalNetworkUsageDescription`.
  - `macos/Runner/DebugProfile.entitlements` & `macos/Runner/Release.entitlements`: configured `com.apple.security.network.server`, `com.apple.security.network.client`, `com.apple.security.files.user-selected.read-write`, and `com.apple.security.files.downloads.read-write`.
- **macOS Storage Diagnostics (`lib/platform/macos_storage_diagnostics_adapter.dart`):** Implemented `MacosStorageDiagnosticsAdapter` using BSD-compatible `df -k -P` (1024-byte blocks × `1024`, never GNU `-B1`) with an injectable `MacosProcessRunner`, mount-path-with-spaces parsing, and `CapabilityResult.failed(...)` error handling. Wired into `PlatformAdapterFactory.createStorageDiagnosticsAdapter()`.
- **Apple Virtual Interface Exclusions (`lib/network/network_utils.dart`):** Added `awdl`, `llw`, `anpi`, and `bridge` exclusions while preserving legitimate `en0`, `en1`, Wi-Fi, Windows, Linux, and Android interfaces.
- **iOS Compatibility:** Preserved `ios/Runner/Info.plist` verbatim; kept storage diagnostics and background execution explicitly `unsupported` on iOS (no `df` / `Process.run` / untested Swift `MethodChannel`).
- **Tests (`test/macos_ios_support_test.dart`):** Added 12 focused tests covering BSD `df -k -P` parsing, mount paths with spaces, malformed/negative output, error handling, iOS unsupported adapters, Apple virtual exclusions, physical interface preservation, and `en0` selection.

### Validation Results (on Windows Workstation)

| Check | Result |
|---|---|
| Focused macOS/iOS + Linux + Windows network tests (3 files) | **32 / 32 passed** |
| Full test suite (`flutter test --no-pub --reporter compact`, 49 files) | **334 / 334 passed** (`01:23`) |
| `flutter analyze --no-pub` | **0 errors**, **1 existing warning**, **67 infos** *(0 issues in new files)* |
| `flutter build apk --debug --no-pub` | **Succeeded** (`17.9s`) |
| `flutter build windows --debug --no-pub` | **Succeeded** (`12.2s`) |
| `pubspec.lock` | **Unchanged** |

### Deferred — PENDING NATIVE APPLE HARDWARE VALIDATION

- `flutter build macos --debug` and macOS GUI/sandbox launch check
- `pod install` / `ios/Podfile` generation and `flutter build ios --no-codesign`
- Physical iOS Local Network Privacy prompt & `com.apple.developer.networking.multicast` entitlement verification
- Live LAN transfers across all 7 Apple platform combinations (`macOS ↔ Android/Windows/Linux`, `iOS ↔ Android/Windows/Linux/macOS`)
