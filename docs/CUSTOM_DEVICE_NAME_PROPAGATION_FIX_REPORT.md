# FluxShare — Custom Application Device Name Propagation Fix Report

**Date:** 2026-12-29  
**Branch:** `feature/macos-ios-support`  
**Base Commit:** `9ffafbd676f93ac33ba6ed54e5faa95b22aabb59`  
**Status:** Fix implemented & validated on Windows host; physical Android APK rebuild/reinstall required for live cross-device verification.

---

## 1. Reported Behaviour

The Android receiver had its FluxShare **application** device name configured as **`Ken`** in Settings (`AppSettings.deviceName`), yet the Windows sender's Connected Receivers / Ready area displayed **`FluxShare Device`** instead of **`Ken`**.

---

## 2. Root Cause Analysis

1. **Before Phase 9 (`d8daf51`) / Follow-up (`9ffafbd`):**
   - `AppSettings` persisted `"Ken"` to `fluxshare_app_settings.json` (`_deviceName = "Ken"`).
   - `LocalServer.localDeviceName` defaulted to `'FluxShare Device'`.
   - `main.dart` never copied `AppSettings().deviceName` into `LocalServer().localDeviceName`.
   - `SettingsScreen` never synced `LocalServer().localDeviceName` when the user saved a new custom name.
   - `ReceiveFileScreen` read `localServer.localDeviceName` directly instead of resolving the authoritative custom name from `AppSettings().deviceName`.
   - Therefore, even when `"Ken"` was saved inside FluxShare Settings, the receiver still transmitted `'FluxShare Device'` in `RECEIVER_JOINED`.
2. **Remaining gap after `9ffafbd`:**
   - `AppSettings.init()` did not trim/ignore blank JSON `deviceName` entries.
   - `ReceiveFileScreen._joinRoom()` and `_joinRoomDirect()` still trusted `localServer.localDeviceName` directly instead of reconciling it with `AppSettings().deviceName` (the authoritative user-configured FluxShare display name) before sending `RECEIVER_JOINED` and `RECEIVER_READY`.
   - `AppSettings` lacked a clean test override hook for genuine disk persistence + simulated restart regression testing.

---

## 3. Data Flow After the Fix

```text
User sets "Ken" in SettingsScreen
  -> AppSettings.setDeviceName("Ken") persists "Ken" to fluxshare_app_settings.json
  -> SettingsScreen updates LocalServer().localDeviceName = "Ken"

On App Restart (lib/main.dart)
  -> AppSettings.init() loads "Ken" (trims; ignores empty/whitespace values)
  -> DeviceIdentityService.isGenericDefaultName("Ken") == false
     -> OS device name lookup is SKIPPED ("Ken" is NOT overwritten)
  -> LocalServer().localDeviceName = "Ken"

On Receiver Join (PIN or Direct IP in ReceiveFileScreen)
  -> effectiveDeviceName = DeviceIdentityService.mergeDeviceName(
       incoming: AppSettings().deviceName,     // "Ken" (authoritative)
       existing: localServer.localDeviceName,
       fallback: localServer.localDeviceName,
     )
  -> localServer.localDeviceName = effectiveDeviceName
  -> wsService.sendReceiverJoined(peerId, deviceName: "Ken", platform, ip)
  -> wsService.sendReceiverReady(peerId, deviceName: "Ken", availableStorageBytes)

On Windows Host (LocalServer + SendFileScreen)
  -> RECEIVER_JOINED stores ConnectedReceiver(peerId, deviceName: "Ken", status: connected)
  -> RECEIVER_READY merges name ("Ken" preserved even against generic placeholders)
  -> connectedReceiversStream notifies SendFileScreen
  -> Ready area renders r.deviceName == "Ken"
```

---

## 4. Files Modified

- `lib/models/app_settings.dart` — Trim/ignore blank `deviceName` values on `init()`; add `@visibleForTesting resetForTesting({File? settingsFile})` to support disk-backed restart tests.
- `lib/screens/receive_file/receive_file_screen.dart` — Resolve `effectiveDeviceName` from `AppSettings().deviceName` in both `_joinRoom()` and `_joinRoomDirect()`, sync `localServer.localDeviceName`, and send `effectiveDeviceName` in both `sendReceiverJoined` and `sendReceiverReady`.
- `test/custom_device_name_propagation_test.dart` — Added regression tests covering all 8 requested scenarios (`"Ken"` disk load, simulated restart, `RECEIVER_JOINED`, `RECEIVER_READY`, OS fallback skipped, `LocalServer` sync, host preservation against generic updates, and generic fallback only when blank).

No changes were made to the Ready UI layout, PIN/direct-IP joining, Protocol v1 schema, cooperative forwarding, UCB1, RoundRobin, or AIMD.

---

## 5. Validation Results

- `dart format`: clean across modified Dart files.
- Focused tests (`test/custom_device_name_propagation_test.dart`, `test/app_settings_test.dart`, `test/receiver_device_identity_test.dart`): **16 / 16 passed**.
- Full test suite (`flutter test --no-pub --reporter compact`, 52 files): **348 / 349 passed**; 1 transient timing flake in `test/cooperative_forwarding_test.dart` (`LocalServer relays CHUNK_AVAILABLE and Receiver B downloads verified chunk from Receiver A`) passed **2 / 2** immediately on isolated re-run.
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **69 infos** (70 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`4.3s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`12.2s`).
- `pubspec.lock`: **unchanged**.

---

## 6. Physical Device Note

Live verification requires rebuilding and reinstalling the updated Android APK (`build\app\outputs\flutter-apk\app-debug.apk`) on the phone where `"Ken"` is configured, alongside the updated Windows executable (`build\windows\x64\runner\Debug\fluxshare.exe`).
