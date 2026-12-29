# FluxShare Phase 5 — Linux Desktop Support Audit

**Date:** 2026-12-29  
**Branch:** `feature/linux-desktop-support`  
**Base Commit (`origin/main`):** `aa22577a4f9d9245d19d37a3b0e21ab806778556`  
**Mode:** Read-only audit — no `linux/` runner generated, no production code or dependencies modified, nothing committed or pushed.

---

## 1. Architecture Reuse Assessment

Thanks to Phases 2–4, nearly the entire FluxShare core is already Linux-ready with **zero redesign required**:

| Module / Component | Linux Reuse Status | Evidence |
|---|---|---|
| `lib/platform/platform_info.dart` | **Reuse unchanged** | Already returns `'linux'` and `DevicePlatform.Linux`; `isLinux == true`, `isDesktop == true`. |
| `lib/platform/platform_capabilities.dart` | **Reuse unchanged** | Typed `CapabilityResult<T>` (`supported` / `unsupported` / `failed`) and 4 adapter interfaces. |
| `lib/platform/platform_adapters.dart` | **Small addition** | Already returns `UnsupportedBackgroundExecutionAdapter` & `UnsupportedNetworkLockAdapter` on Linux (zero Android MethodChannel calls). Needs `LinuxStorageDiagnosticsAdapter` wired in `PlatformAdapterFactory.createStorageDiagnosticsAdapter()`. |
| `lib/protocol/protocol_constants.dart` | **Reuse unchanged** | Pure Dart protocol v1 constants & version validation. |
| `lib/network/local_server.dart` | **Reuse unchanged** | Shelf HTTP/WS on `InternetAddress.anyIPv4` with ephemeral fallback; `platform` already reports `'linux'`. |
| `lib/network/network_utils.dart` | **Reuse unchanged** | Already matches Linux Wi-Fi (`wlan*`, `wlp*`, `wl*`) and Ethernet (`eth*`, `en*`, `enp*`, `ens*`), and excludes `vboxnet*`, `docker*`, `virbr*`, `tun*`, `tap*`, `tailscale*`, `zerotier*`, `wireguard*`, `wg`? *(check `wg` prefix in tests)*. |
| `lib/discovery/discovery_service.dart` | **Reuse unchanged** | UDP `0.0.0.0:8888` with `reuseAddress: true` and `reusePort: !Platform.isWindows` (both `true` on Linux — supported on Linux kernels >= 3.9). |
| `lib/transfer/*` & `lib/scheduler/*` | **Reuse unchanged** | Pure Dart chunk streaming, `RandomAccessFile`, SHA-256, AIMD, RoundRobin/UCB1/SequentialPriority. |
| `lib/services/storage_path_service.dart` | **Reuse unchanged** | Uses `path_provider_linux` (`XDG_DOWNLOAD_DIR` / `~/Downloads/FluxShare`), falling back to `getApplicationDocumentsDirectory()`. |

---

## 2. Plugin & Dependency Compatibility Matrix

Verified directly from `.flutter-plugins-dependencies` and `lib/`:

| Package | Version | Linux Native Support | Notes |
|---|---|---|---|
| `device_info_plus` | `10.1.2` | **Yes** | Pure Linux plugin included |
| `file_picker` | `8.0.7` | **Yes** | Uses GTK / zenity / xdg desktop portal |
| `network_info_plus` | `5.0.3` | **Yes** | Uses NetworkManager / D-Bus |
| `path_provider` (`path_provider_linux`) | `2.1.5` (`2.2.1`) | **Yes** | Resolves XDG user directories (`Downloads`, `Documents`) |
| `permission_handler` | `11.4.0` | **No Linux impl** | **Zero call sites in `lib/`** — safe on Linux today; future calls must guard against `!PlatformInfo.isLinux` |
| `shelf`, `shelf_router`, `shelf_web_socket`, `web_socket_channel`, `crypto`, `http`, `uuid`, `flutter_riverpod` | — | **Yes (Pure Dart)** | Platform-independent |

---

## 3. Linux System Requirements & Environment Considerations

### Required Linux Build Packages (Ubuntu / Debian)
```bash
sudo apt-get update && sudo apt-get install -y \
  clang cmake ninja-build pkg-config \
  libgtk-3-dev liblzma-dev libstdc++-12-dev
```
*(Optional runtime helpers for `file_picker`: `zenity` or `xdg-desktop-portal`.)*

### Network, Firewall & Filesystem Notes
- **Firewall (UFW / firewalld):**
  - Inbound & outbound **UDP `8888`** (peer presence & PIN room discovery).
  - Inbound & outbound **TCP `<serverPort>`** (default `8080` or ephemeral fallback) for HTTP chunks + WebSocket `/ws`.
  - Document commands (`sudo ufw allow 8888/udp`, `sudo ufw allow 8080/tcp`) without disabling the firewall.
- **Storage diagnostics (`LinuxStorageDiagnosticsAdapter`):**
  - Recommended zero-dependency implementation: POSIX `df -B1 -P "<path>"` (returns exact available bytes as 64-bit integer, matching the injected `ProcessRunner` pattern of `WindowsStorageDiagnosticsAdapter`).
  - Handles empty path, non-existent path, non-zero exit code, malformed output, and `ProcessException` cleanly via `CapabilityResult.failed(...)`.
- **File permissions & sandboxing:** Standard POSIX user permissions apply under `~/Downloads/FluxShare`; no Snap/Flatpak sandbox is enabled by default.
- **Workstation note:** This host is Windows 11 with `C:\Windows\system32\wsl.exe` installed; native Linux compilation (`flutter build linux --debug`) requires either a configured Linux Flutter SDK inside WSL or a native Linux machine.

---

## 4. Cross-Platform Transfer Compatibility

- **Linux ↔ Android:** Expected to work unchanged (shared Protocol v1, UDP `8888`, HTTP/WS, `DevicePlatform.Linux`).
- **Linux ↔ Windows:** Expected to work unchanged (both use canonical platform IDs and Protocol v1).
- **Linux ↔ Linux:** Expected to work unchanged.
- **Status:** All three remain **unverified at runtime** until compiled and tested on a Linux environment.

---

## 5. Risks & Blockers

1. **No native Linux toolchain verified on this Windows host:** Linux compilation (`flutter build linux --debug`) and GTK launch smoke test cannot run natively on Windows without WSL/Linux Flutter setup.
2. **Linux `df` output variation:** BusyBox vs. GNU coreutils formatting differs; use POSIX `-P` and parse cleanly with unit tests covering both layouts.
3. **WireGuard `wg*` interface naming:** `NetworkUtils.isExcludedInterface()` checks `wireguard` and `nordlynx`, not short `wg0` — add `name.startsWith('wg')` when implementing Linux tests if needed.
4. **Desktop window close / cleanup:** Ensure `LocalServer.stop()` and `DiscoveryService` sockets close cleanly on app shutdown (same as Windows).

---

## 6. Testing Strategy

| Test | Can Run on Windows? | Requires Linux Environment? |
|---|---|---|
| `LinuxStorageDiagnosticsAdapter` unit tests (mocked `df` output, errors, invalid paths) | **Yes** | No (live `df` check runs when `Platform.isLinux`) |
| `NetworkUtils` Linux interface naming (`wlp3s0`, `enp0s3`, `docker0`, `virbr0`, `br-*`, `wg0`) | **Yes** (`customInterfaces`) | No |
| `PlatformInfo` & `DevicePlatform.Linux` & `Protocol v1` compatibility | **Yes** | No |
| Android APK & Windows debug regression builds | **Yes** | No |
| `flutter build linux --debug` | No | **Yes** (Linux host or WSL) |
| GTK UI launch, resize & `file_picker` smoke test | No | **Yes** |
| Real LAN Linux ↔ Android / Linux ↔ Windows PIN & file transfer | No | **Yes** |

---

## 7. Estimated Implementation Stages

1. **Stage 1:** Generate `linux/` runner (`flutter create --platforms=linux . --no-pub`), preserve `android/`, `ios/`, `windows/`, `.metadata`.
2. **Stage 2:** Add `lib/platform/linux_storage_diagnostics_adapter.dart` (injected `ProcessRunner` + `df -B1 -P`) and wire into `PlatformAdapterFactory`.
3. **Stage 3:** Add `test/linux_support_test.dart` (adapter unit tests + Linux interface naming tests) and update `NetworkUtils.isExcludedInterface()` only if needed (e.g., `wg0`).
4. **Stage 4:** Run `flutter analyze --no-pub`, full `flutter test`, Android APK & Windows debug regression builds.
5. **Stage 5:** Compile and runtime-test on Linux/WSL when available; document results in `docs/LINUX_SUPPORT_REPORT.md`, commit, and push `feature/linux-desktop-support`.

---

## 8. Phase 5 Implementation Summary & Validation Results

### Implemented Changes

- **Linux Runner (`linux/`):** Generated via `flutter create --platforms=linux . --no-pub`; removed template `test/widget_test.dart`; restored `android` and `windows` alongside `linux` in `.metadata`; updated GTK window/header titles in `linux/runner/my_application.cc` to `"FluxShare"`.
- **Storage Diagnostics (`lib/platform/linux_storage_diagnostics_adapter.dart`):** Implemented `LinuxStorageDiagnosticsAdapter` using POSIX `df -B1 -P` with an injectable `LinuxProcessRunner`, parsing total/used/available bytes safely and handling empty paths, missing executables, non-zero exit codes, and malformed output via `CapabilityResult.failed(...)`. Wired into `PlatformAdapterFactory.createStorageDiagnosticsAdapter()`.
- **Linux Virtual Interface Exclusions (`lib/network/network_utils.dart`):** Added `br-`, `veth`, `cni`, `flannel`, `lxc`, `lxd`, `wg`, and `zt` prefix exclusions while preserving physical Wi-Fi (`wlp3s0`, `wlan0`) and Ethernet (`enp0s3`, `ens33`, `eth0`).
- **Tests (`test/linux_support_test.dart`):** Added 11 focused tests covering `parseDfOutput`, mount paths with spaces, malformed/negative output, error handling, Linux factory/live guards, virtual adapter exclusions, physical interface preservation, and `wlp3s0` selection.

### Validation Results (on Windows Workstation)

| Check | Result |
|---|---|
| Focused Linux + Windows network tests (2 files) | **20 / 20 passed** |
| Full test suite (`flutter test --no-pub --reporter compact`, 48 files) | **322 / 322 passed** (`00:48`) |
| `flutter analyze --no-pub` | **0 errors**, **1 existing warning**, **67 infos** *(0 issues in new files)* |
| `flutter build apk --debug --no-pub` | **Succeeded** (`19.3s`) |
| `flutter build windows --debug --no-pub` | **Succeeded** (`12.4s`) |
| `pubspec.lock` | **Unchanged** |

### Deferred Tests — PENDING NATIVE LINUX TESTING

*(Not failed — deferred to a native Linux machine or configured WSL Linux Flutter toolchain)*

- [ ] **Native Linux build** (`flutter build linux --debug`)
- [ ] **GTK application launch & UI resize smoke test**
- [ ] **Linux ↔ Android LAN discovery & file transfer**
- [ ] **Linux ↔ Windows LAN discovery & file transfer**
- [ ] **Linux ↔ Linux LAN discovery & file transfer**
