# FluxShare — Receiver Device Name Follow-Up Investigation Report

**Date:** 2026-12-29  
**Branch:** `feature/macos-ios-support`  
**Base Commit:** `d8daf51eb9c75a234890cf4429e9befe14c06629`  
**Status:** Fix implemented & validated on Windows host; physical Android rebuild/reinstall required for live cross-device verification.

---

## 1. Observed Bug

After Phase 9 (`d8daf51`), the Windows sender displayed literal **`"Receiver"`** in its Connected Receivers / Ready area instead of the connected Android device's name, while the receiver successfully connected and reached `Ready` status.

---

## 2. Complete Name Transmission Trace

| Stage | Location | Value before this fix | Value after this fix |
|---|---|---|---|
| 1. Startup name resolution | `lib/main.dart:24-29` | Calls `DeviceIdentityService.resolveLocalDeviceName()` if generic | Unchanged |
| 2. LocalServer sync | `lib/main.dart:37` | `server.localDeviceName = settings.deviceName` | Unchanged |
| 3. Settings rename | `lib/screens/settings/settings_screen.dart:716` | Updated `AppSettings` only (`LocalServer().localDeviceName` stayed stale until restart) | Also updates `LocalServer().localDeviceName = newName` |
| 4. Initial WS connect | `lib/network/websocket_service.dart:42-48` | Sends `PEER_JOIN` with `peerId` only (ignored for `ConnectedReceiver` display name) | Unchanged |
| 5. Join registration | `lib/screens/receive_file/receive_file_screen.dart:200,385` | Sends `RECEIVER_JOINED` with `deviceName: localServer.localDeviceName` | Unchanged |
| 6. Ready notification (UI) | `lib/screens/receive_file/receive_file_screen.dart:227,412` | Sends `RECEIVER_READY` with `deviceName: localServer.localDeviceName` | Unchanged |
| 7. Ready notification (retry) | `lib/transfer/batch_transfer_coordinator.dart:285` | **Omitted `deviceName`**, so `WebSocketService.sendReceiverReady` sent literal `'Receiver'` | Passes `deviceName: localServer.localDeviceName` |
| 8. `sendReceiverReady` default | `lib/network/websocket_service.dart:108` | Defaulted `String deviceName = 'Receiver'` and always sent `'deviceName': 'Receiver'` on the wire | `String? deviceName`; omits `deviceName` key when null/empty |
| 9. Host `mergeDeviceName` | `lib/services/device_identity_service.dart:47-48` | When both `incoming` and `existing` were generic, returned **`trimmedIncoming`**, so incoming `'Receiver'` **overwrote** existing `'FluxShare Device'` | Preserves `trimmedExisting` over any generic incoming placeholder |
| 10. Ready UI rendering | `lib/screens/send_file/send_file_screen.dart:1567` | Renders `r.deviceName` from `_connectedReceivers` fed by `server.connectedReceiversStream` | Unchanged |

---

## 3. Exact Root Cause (Why Phase 9 Did Not Resolve `"Receiver"`)

There was a subtle **Phase 9 regression** combined with a **missed sender call site** (and likely an **un-rebuilt Android APK** during live testing):

1. **Why the label changed from `"FluxShare Device"` to `"Receiver"`:**
   - Before Phase 9 (`586e60f`), `LocalServer`'s `RECEIVER_READY` handler did **not** pass `deviceName` to `copyWith(...)`, so `RECEIVER_JOINED`'s name (`'FluxShare Device'`) remained visible.
   - Phase 9 (`d8daf51`) added `deviceName: deviceName` into `copyWith(...)` on `RECEIVER_READY` and routed it through `DeviceIdentityService.mergeDeviceName(...)`.
   - However, `mergeDeviceName` fell through to `if (trimmedIncoming.isNotEmpty) return trimmedIncoming;` after checking non-generic names.
   - Therefore, whenever `RECEIVER_READY` arrived with `deviceName: 'Receiver'` (from `WebSocketService.sendReceiverReady`'s default), it **overwrote** an existing `'FluxShare Device'` entry with literal `'Receiver'`.
2. **Where `'Receiver'` originated on the wire:**
   - `BatchTransferCoordinator.retryFile()` (`lib/transfer/batch_transfer_coordinator.dart:285`) was missed in Phase 9 and omitted `deviceName`, causing `WebSocketService.sendReceiverReady` to send literal `'Receiver'`.
   - Any pre-Phase-9 Android APK also omits `deviceName` in `receive_file_screen.dart`'s `sendReceiverReady(...)` calls, transmitting literal `'Receiver'`.
3. **Settings staleness:**
   - Updating the device name in `SettingsScreen` did not update `LocalServer().localDeviceName`, leaving future room joins/hosts with the old name until restart.

### Event Payloads Before vs. After

**Before (`sendReceiverReady` called without `deviceName`):**
```json
{
  "protocolVersion": 1,
  "type": "RECEIVER_READY",
  "sessionId": "",
  "peerId": "peer_android_1",
  "deviceName": "Receiver",
  "timestamp": 1700000000000
}
```

**After (`sendReceiverReady` called without `deviceName`):**
```json
{
  "protocolVersion": 1,
  "type": "RECEIVER_READY",
  "sessionId": "",
  "peerId": "peer_android_1",
  "timestamp": 1700000000000
}
```

**Merge behavior (`existing: 'FluxShare Device'`, `incoming: 'Receiver'`):**
- Before: `'Receiver'` (overwrote existing entry)
- After: `'FluxShare Device'` (never lets generic placeholder overwrite existing entry)

---

## 4. Files Modified

- `lib/services/device_identity_service.dart` — Prefer `trimmedExisting` over `trimmedIncoming` when both are generic placeholders.
- `lib/network/websocket_service.dart` — Make `sendReceiverReady.deviceName` optional (`String?`) and omit the key when null/empty instead of sending literal `'Receiver'`.
- `lib/transfer/batch_transfer_coordinator.dart` — Pass `deviceName: localServer.localDeviceName` in `retryFile()`.
- `lib/screens/settings/settings_screen.dart` — Sync `LocalServer().localDeviceName = newName` when saving a new device name in Settings.
- `test/receiver_device_identity_test.dart` — Added regression tests for:
  - Generic `'Receiver'` not overwriting `'FluxShare Device'` (helper & live WS test).
  - Generic initial join `'Receiver'` upgraded by subsequent real `RECEIVER_READY` (`'OnePlus 12'`) and protected from duplicate generic join.
  - `WebSocketService.sendReceiverReady` omitting `deviceName` when unspecified.

No changes were made to the Ready UI layout, PIN/direct-IP joining, Protocol v1 schema, cooperative forwarding, UCB1, RoundRobin, or AIMD.

---

## 5. Validation Results

- `dart format`: clean across modified Dart files.
- Focused tests (`test/receiver_device_identity_test.dart`, `test/room_discovery_and_pin_join_regression_test.dart`, `test/receiver_connection_and_http404_fix_test.dart`): **30 / 30 passed**.
- Full test suite (`flutter test --no-pub --reporter compact`, 51 files): **344 / 344 passed**.
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **68 infos** (69 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`18.2s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`16.0s`).
- `pubspec.lock`: **unchanged**.

---

## 6. Required Physical Device Step

If the physical Android device is still running an APK built before Phase 9 (`d8daf51`), it will continue to transmit its old generic name until the updated Android APK is rebuilt and reinstalled on that device. Live Windows ↔ Android Ready-area verification requires running both the updated Windows build and updated Android APK.
