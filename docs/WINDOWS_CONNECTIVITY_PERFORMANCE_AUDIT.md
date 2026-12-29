# FluxShare — Windows PIN Connectivity & Transfer Performance Audit

**Date:** 2026-12-29  
**Branch:** `platform/windows-support` (`0767561`)  
**Mode:** Diagnostic only — zero production code modified, nothing committed or pushed.

---

## Executive Summary

1. **Issue A (Windows PIN Connectivity — CONFIRMED ROOT CAUSE):**  
   `NetworkUtils._isExcludedInterface()` and `NetworkUtils._getInterfaceBaseScore()` use Unix/Android interface names (`vboxnet`, `wlan`, `wifi`) and fail on Windows interface names. On this workstation, **`Ethernet 3` (`192.168.56.1`, VirtualBox Host-Only)** scores **`100`**, beating the real **`Wi-Fi 2` (`192.168.31.171`, AirFiber)** which scores **`60`**. As a result, Windows advertises and scans the **wrong subnet (`192.168.56.0/24`)** instead of the LAN subnet (`192.168.31.0/24`).
2. **Issue B (Transfer Performance: ~147 MB in 15–25s = 5.9–9.8 MB/s — MULTIPLE FACTORS IDENTIFIED):**  
   Not caused by a single bug. The primary contributors are (a) running a **JIT Debug build** (`build\windows\x64\runner\Debug\fluxshare.exe`), (b) per-chunk **`_raf!.flush()`** + uncoalesced buffer writes inside a single FIFO queue, (c) **double SHA-256** (pure-Dart in-flight per chunk + full-file re-read at completion), (d) **AIMD starting at `allowedConcurrency = 2`** with idle workers polling every `40 ms`, and (e) real wireless link conditions.

---

## 1. Issue A — PIN-Based Connectivity Root Cause

### Complete PIN Flow Trace

1. **Host (Windows):**
   - `DiscoveryService.startRoomHost()` binds UDP `0.0.0.0:8888` with `reusePort: !Platform.isWindows`.
   - Calls `NetworkUtils.getLocalIpAddress()` (`lib/discovery/discovery_service.dart:139, 209, 259`).
   - On receiving `DISCOVER_ROOM` with matching `pin`, replies twice with `ROOM_FOUND(pin, roomId, ip: localIp, port, deviceName)`.
2. **Receiver (Android or Windows):**
   - `DiscoveryService.discoverRoomResult()` calls `NetworkUtils.getLocalIpAddress()` (`lib/discovery/discovery_service.dart:420`) and `NetworkUtils.getDiscoveryTargets(localIpOverride: localIp)` (`:421`).
   - Sends initial UDP broadcasts + 300 ms periodic repeats.
   - After `350 ms`, dispatches a **fallback unicast wave across `prefix.1–254`** derived solely from `localIp` (`:474–488`).
   - Matches `ROOM_FOUND` and resolves `resolvedIp`: prefers `reply.ip` if same subnet as `localIp`, otherwise falls back to `datagram.address.address` (`:511–521`).

### Exact Failure Location & Live Evidence

**Live Windows network interfaces inspected on this workstation:**

| InterfaceAlias | IPv4 Address | Prefix | Actual Role | `_isExcludedInterface()` | `_getInterfaceBaseScore()` | Subnet Bonus | **Total Score** |
|---|---|---|---|---|---|---|---|
| `Ethernet 3` | `192.168.56.1` | `/24` | **VirtualBox Host-Only (virtual!)** | `false` *(misses Windows name)* | `70` (`startsWith('eth')`) | `+30` | **`100` (SELECTED ❌)** |
| `Wi-Fi 2` | `192.168.31.171` | `/24` | **Real Wi-Fi (AirFiber)** | `false` | `30` *(misses hyphen in `'wi-fi'`!)* | `+30` | **`60` (LOST ❌)** |

**Source code evidence (`lib/network/network_utils.dart:102–144`):**
- Line 115 only excludes `vboxnet*` (Linux/macOS naming). It does **not** exclude Windows virtual adapters (`192.168.56.*`, VirtualBox/Hyper-V/WSL/VMware).
- Line 135 checks `name.startsWith('wifi')` (no hyphen). Windows names Wi-Fi adapters `"Wi-Fi"` / `"Wi-Fi 2"` (with a hyphen), so real Wi-Fi drops from score `85` to the unknown fallback score **`30`**.
- **Consequence when Windows hosts:** Windows advertises `192.168.56.1` in `ROOM_FOUND` and displays `192.168.56.1` as its Host IP.
- **Consequence when Windows discovers:** `discoverRoomResult()` scans `192.168.56.1–254` instead of `192.168.31.1–254`, completely missing the Android host on the fallback unicast wave.
- **Why Direct IP works:** Direct IP bypasses `NetworkUtils.getLocalIpAddress()` and `DiscoveryService` entirely.

### Windows Firewall Check (Live)

| Name | Enabled | Direction | Action | Profile | Protocol | LocalPort | Program |
|---|---|---|---|---|---|---|---|
| `fluxshare` | `True` | `Inbound` | `Allow` | `Public` | `TCP` | `Any` | `D:\projects\flux share\build\windows\x64\runner\debug\fluxshare.exe` |
| `fluxshare` | `True` | `Inbound` | `Allow` | `Public` | `UDP` | `Any` | `D:\projects\flux share\build\windows\x64\runner\debug\fluxshare.exe` |

Active network profile: `AirFiber` on `Wi-Fi 2` = **`Public`**. Both TCP and UDP inbound Allow rules are **already present** for the Debug executable, so Firewall is **not** blocking the current Debug build on this workstation. *(Note: moving to a Release executable path will trigger a new Windows Firewall prompt.)*

### Android vs. Windows Implementation Differences

| Aspect | Android | Windows |
|---|---|---|
| Wi-Fi interface name | `wlan0` (score `85` + `30` = `115`) | `Wi-Fi 2` (score `30` + `30` = `60` — **bug!**) |
| VirtualBox Host-Only | Not present | `Ethernet 3` / `192.168.56.1` (score `70` + `30` = `100` — **bug!**) |
| `reusePort` on UDP socket | `true` | `false` (`!Platform.isWindows`) |
| Multicast lock | Native `WifiManager.MulticastLock` | `UnsupportedNetworkLockAdapter` (no-op) |

---

## 2. Issue B — Transfer Performance Bottleneck Analysis

Observed real-world test: **~147 MB video in 15–25s (~5.9–9.8 MB/s = ~47–78 Mbps)**.

### Code-Verified Bottlenecks

| Rank | Bottleneck | Source Location | Impact |
|---|---|---|---|
| **1** | **Debug-mode JIT build tested** (`Debug\fluxshare.exe`) | Test binary | Pure-Dart `package:crypto` SHA-256 and `debugPrint` logging run significantly slower in Debug JIT than AOT Release mode. |
| **2** | **Per-chunk `flush()` + uncoalesced buffer writes on global queue** | `lib/file/chunk_manager.dart:61–83` | Calls `await _raf!.flush()` after **every single chunk** and loops `for (final buf in buffers) { await _raf!.writeFrom(buf); }` inside one global FIFO `_writeQueue`. At 2 MB chunks (~74 chunks for 147 MB), that is 74 NTFS flush barriers and thousands of tiny async writes blocking all workers. |
| **3** | **Double SHA-256 verification** | `lib/transfer/chunk_downloader.dart:84,149` + `lib/transfer/transfer_engine.dart:481` | Computes SHA-256 on the main isolate while draining HTTP bytes, then **re-reads all 147 MB from disk** to compute whole-file SHA-256 in `_finalizeTransferGate()`. |
| **4** | **AIMD starts at `allowedConcurrency = 2` + `40 ms` idle poll** | `lib/transfer/peer_concurrency_manager.dart:14` + `lib/transfer/transfer_worker.dart:94` | Even with `concurrentWorkers = 5`, single-peer transfers are capped at `2` in-flight chunks initially, ramping `+1` per 2 successes; idle workers spin-sleep `40 ms`. |
| **5** | **Single-file HTTP serving path** | `lib/network/local_server.dart:552, 635` | Already streams via `file.openRead(offset, offset + length)` (no full-chunk `readChunk()` open/close overhead here). |

*(No artificial sleep exists between successful chunk downloads in `TransferWorker` — the `40 ms` delay only fires when `getNextWork()` returns `null`.)*

---

## 3. Existing vs. Missing Tests

- **Existing relevant tests:**
  - `test/hotspot_discovery_and_connection_test.dart`
  - `test/room_discovery_and_pin_join_regression_test.dart`
  - `test/discovery_packet_test.dart`
  - `test/peer_concurrency_test.dart`
  - `test/p2p_transfer_engine_integration_test.dart`
- **Missing tests:**
  1. `NetworkUtils` scoring test with Windows interface names (`Wi-Fi`, `Wi-Fi 2`, `Ethernet 3` + `192.168.56.1` VirtualBox Host-Only).
  2. Multi-interface `DiscoveryService.discoverRoomResult()` test confirming the fallback unicast wave scans **all** eligible local subnets rather than only `scored.first`.
  3. Reproducible 147 MB throughput benchmark separating network time, SHA-256 time, and `ChunkWriterSession` disk flush time (Debug vs. Release, Windows ↔ Android).

---

## 4. Recommended Minimal Fixes (Ordered by Priority)

1. **[P0 — Fix Windows PIN Discovery] Fix `NetworkUtils` interface scoring & virtual adapter filtering (`lib/network/network_utils.dart`):**
   - Match `name.startsWith('wi-fi')` (and `contains('wi-fi')` / `contains('wireless')`) at Wi-Fi score `85`.
   - Exclude / heavily deprioritize known virtual subnets/adapters (`192.168.56.*`, `vethernet`, `virtualbox`, `vmware`, `hyper-v`).
   - Add unit tests covering Windows `Wi-Fi 2` vs `Ethernet 3 (192.168.56.1)`.
2. **[P1 — Harden Multi-Interface PIN Discovery] Update `DiscoveryService.discoverRoomResult()` (`lib/discovery/discovery_service.dart`):**
   - Dispatch the fallback unicast wave across **all** eligible private `/24` subnets from `getAllLocalIpAddresses()` (not just the single top-scored `localIp`).
3. **[P2 — Benchmark Before Optimizing]**
   - Measure **Release** mode throughput (`flutter build windows --release` + Android `--release`) on the same 147 MB video before changing transfer engine code.
   - Add timing instrumentation separating HTTP body read, in-flight SHA-256, `writeVerifiedChunk` flush time, and whole-file final SHA-256.
4. **[P3 — Disk Write Optimization (if benchmark confirms I/O bottleneck)]**
   - Coalesce chunk `List<List<int>>` buffers with `BytesBuilder(copy: false)` before a single `writeFrom()`, and remove per-chunk `flush()` in favor of periodic / close-time `flush()`.

---

## 5. Additional Logs / Data Needed for Next Step

- Live Android + Windows console logs from a failed PIN join attempt to confirm whether Android received `ROOM_FOUND` with `192.168.56.1` or timed out completely.
- A **Release-build** 147 MB transfer timing comparison (Windows → Android and Android → Windows) on the same Wi-Fi network (2.4 GHz vs. 5 GHz link rate noted).

---

## 6. P0 & P1 Fix Implementation Summary (Uncommitted — Awaiting Review)

### Implemented Changes

1. **`lib/network/network_utils.dart` (P0):**
   - Exposed `isExcludedInterface()`, `getInterfaceBaseScore()`, `isLikelyVirtualSubnet()`, and `getEligibleDiscoverySubnetPrefixes()`.
   - Added Windows/cross-platform virtual adapter exclusions (`vethernet`, `virtualbox`, `vmware`, `vmnet`, `hyper-v`, `wsl`, `npcap`, `tailscale`, `zerotier`, `hamachi`, `wireguard`, `nordlynx`, `teredo`, `isatap`, `bluetooth`, `local area connection*`, and substring checks for `virtualbox`, `vmware`, `hyper-v`, `host-only`, `loopback`).
   - Added `wi-fi` and `wireless` matching to `getInterfaceBaseScore()` (score `85`) and `ethernet` (score `70`).
   - Deprioritized default VirtualBox Host-Only subnet `192.168.56.*` (`-90`) so physical Wi-Fi (`192.168.31.171`, score `115`) and physical Ethernet (`100`) always beat VirtualBox (`-20`).
   - Verified live on this Windows host:
     - `192.168.31.171` on `Wi-Fi 2` (score=`115`) — **selected**
     - `192.168.56.1` on `Ethernet 3` (score=`-20`) — **deprioritized**
2. **`lib/discovery/discovery_service.dart` (P1):**
   - Updated `discoverRoomResult()` fallback unicast wave to scan up to `2` eligible physical local `/24` subnets from `NetworkUtils.getEligibleDiscoverySubnetPrefixes()`, skipping virtual subnets when physical subnets exist and deduplicating all probed IPs via `probedIps`.
   - Preserved existing UDP protocol, port `8888`, PIN format, and timeouts unchanged.
3. **`test/windows_network_interface_selection_test.dart` (New — 9 tests):**
   - Covers `Wi-Fi 2` over VirtualBox `Ethernet 3`, Wi-Fi naming variations, virtual/VPN exclusions, physical Ethernet fallback, hotspot > Wi-Fi > Ethernet priority, no-eligible-interface handling, multi-subnet deduplication, virtual-only fallback, and live Windows host check.

### Validation Results

| Check | Result |
|---|---|
| Focused network & PIN discovery tests (4 files) | **35 / 35 passed** |
| Full test suite (`flutter test --no-pub --reporter compact`, 46 files) | **303 / 303 passed** (`01:19`) |
| `flutter analyze --no-pub` | **0 errors**, **1 existing warning**, **67 infos** *(0 warnings in new files after fixing `_FakeNetworkInterface.index`)* |
| `flutter build apk --debug --no-pub` | **Succeeded** (`19.5s`) |
| `flutter build windows --debug --no-pub` | **Succeeded** (`12.6s`) |
| `pubspec.lock` | **Unchanged** |
| Transfer-engine performance code | **Untouched** |

### Remaining Physical-Device Tests

- Re-test **Android → Windows PIN join** and **Windows → Android PIN join** on the same Wi-Fi network using the newly rebuilt `build\windows\x64\runner\Debug\fluxshare.exe` to confirm end-to-end cross-device discovery succeeds.
- Performance benchmarking (Debug vs. Release, 147 MB video) remains deferred until approved.
