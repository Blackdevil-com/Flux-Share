# FluxShare — Receiver Device Identity Fix Report

**Date:** 2026-12-29  
**Branch:** `feature/macos-ios-support`  
**Base Commit:** `586e60fc9b6a95af8076d46ea1c48fd05022073a`

---

## 1. Root Cause

Three gaps caused the sender's Ready area to repeatedly show generic placeholder names (`"FluxShare Device"` / `"Receiver"`) instead of the actual receiver device name:

1. **`device_info_plus` was installed (`^10.1.0`) but never called anywhere in `lib/`:**
   - `AppSettings._deviceName` (`lib/models/app_settings.dart:20`) and `LocalServer.localDeviceName` (`lib/network/local_server.dart:36`) both defaulted to literal `'FluxShare Device'`.
   - `lib/main.dart` never resolved the real OS device name and never copied `AppSettings().deviceName` into `LocalServer().localDeviceName`.
2. **`sendReceiverReady()` omitted `deviceName`:**
   - Both call sites in `lib/screens/receive_file/receive_file_screen.dart` (`:227`, `:411`) omitted `deviceName`, causing `WebSocketService.sendReceiverReady()` to transmit literal `'Receiver'`.
3. **No generic-name overwrite guard on the host:**
   - `LocalServer`'s `RECEIVER_JOINED` and `RECEIVER_READY` handlers did not protect an already-known valid device name from being overwritten by null, empty, whitespace, or generic placeholder strings (`'Flux Share'`, `'FluxShare Device'`, `'Receiver'`), and `RECEIVER_READY` did not propagate updated real names via `copyWith(deviceName: ...)`.

---

## 2. How Device Names Are Obtained Per Platform

Implemented in `lib/services/device_identity_service.dart` using already-installed `device_info_plus` (zero new dependencies):

| Platform | Source | Fallback |
|---|---|---|
| **Android** | `manufacturer` + `model` (deduplicated prefix, e.g. `Samsung SM-S918B` or `Google Pixel 8`) | `Platform.localHostname` → `'Android Device'` |
| **iOS** | `iosInfo.name` (fallback `iosInfo.model`) | `Platform.localHostname` → `'iPhone Device'` |
| **Windows** | `windowsInfo.computerName` | `Platform.localHostname` → `'Windows Device'` |
| **Linux** | `Platform.localHostname` (fallback `linuxInfo.prettyName`) | `'Linux Device'` |
| **macOS** | `macOsInfo.computerName` | `Platform.localHostname` → `'macOS Device'` |

Display names remain strictly separate from stable `peerId` identities.

---

## 3. Files Created & Modified

- **Created:**
  - `lib/services/device_identity_service.dart`
  - `test/receiver_device_identity_test.dart`
  - `docs/RECEIVER_DEVICE_IDENTITY_FIX_REPORT.md`
- **Modified:**
  - `lib/main.dart` (resolves real name when `AppSettings.deviceName` is generic, syncs `LocalServer.localDeviceName` before `server.start()` and `startPeerPresenceListener()`)
  - `lib/screens/receive_file/receive_file_screen.dart` (passes `deviceName: localServer.localDeviceName` in both `sendReceiverReady()` calls)
  - `lib/network/local_server.dart` (uses `DeviceIdentityService.mergeDeviceName()` in `RECEIVER_JOINED` and `RECEIVER_READY`; propagates real name updates cleanly)
  - `docs/ralph/progress.txt`

---

## 4. Validation Results

| Check | Result |
|---|---|
| Focused identity + room + receiver tests (3 files) | **27 / 27 passed** |
| Full test suite (`flutter test --no-pub --reporter compact`, 51 files) | **341 / 341 passed** (`01:19`) |
| `flutter analyze --no-pub` | **0 errors**, **1 existing warning**, **68 infos** |
| `flutter build apk --debug --no-pub` | **Succeeded** (`20.3s`) |
| `flutter build windows --debug --no-pub` | **Succeeded** (`13.4s`) |
| `pubspec.lock` | **Unchanged** |

---

## 5. Remaining Limitations

- Physical Android/iOS/Linux/macOS on-device display name strings (e.g., iOS 16+ generic `"iPhone"` name without Apple entitlement) require verification on real hardware.
- Cooperative forwarding, UCB1, RoundRobin, AIMD, and Protocol v1 schemas were left untouched.
