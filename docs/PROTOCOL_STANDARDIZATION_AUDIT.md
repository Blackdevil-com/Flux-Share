# FluxShare Phase 4 — Protocol Standardization Audit

**Date:** 2026-12-29  
**Branch:** `platform/windows-support` (`7621511`, clean)  
**Mode:** Audit only — zero production code modified, no branch created, nothing committed or pushed.

---

## 1. Existing Protocol Architecture

FluxShare uses a three-plane offline LAN protocol with zero cloud dependency:

1. **Discovery Plane (UDP `0.0.0.0:8888`):** `DiscoveryPacket` JSON datagrams managed by singleton `DiscoveryService`. Supports room PIN discovery (`DISCOVER_ROOM` / `ROOM_FOUND`) and peer presence (`PEER_DISCOVERY` / `PEER_ANNOUNCE`).
2. **Control / Signaling Plane (WebSocket `ws://<host>:<port>/ws` + HTTP POST fallbacks):** Managed by `WebSocketService` (client) and `LocalServer` (Shelf server on `0.0.0.0:<port>`).
3. **Data Plane (HTTP `http://<host>:<port>/...`):** Shelf HTTP routes serving health, single/batch manifests, and chunk byte streams via `file.openRead(offset, offset + length)`.

---

## 2. Message / Event Inventory

### A. UDP Discovery (`lib/discovery/discovery_packet.dart`, port `8888`)

| Action | Direction | Fields Present | Notes |
|---|---|---|---|
| `DISCOVER_ROOM` | Receiver → Host (broadcast + fallback unicast wave) | `action`, `pin` | Sent every `300 ms`; unicast wave after `350 ms` across up to 2 eligible `/24` subnets |
| `ROOM_FOUND` | Host → Receiver (unicast ×2) | `action`, `pin`, `roomId`, `ip`, `port`, `deviceName` | Sent twice to guard against lossy Wi-Fi UDP drops |
| `PEER_DISCOVERY` | Scanner → Peers | `action` | Sent every `400 ms` during `2s` scan |
| `PEER_ANNOUNCE` | Peer → Scanner | `action`, `peerId`, `deviceName`, `platform`, `ip`, `port` | Missing `platform` silently defaults to `'android'` (`discovery_service.dart:386`) |

### B. HTTP Endpoints (`lib/network/local_server.dart`)

| Method & Route | Purpose | Notes |
|---|---|---|
| `GET /health` | Reachability & identity check | Returns `peerId`, `deviceName`, `platform`, app `version` |
| `GET /manifest` | Legacy single-file manifest | Fallback when host is single-file |
| `GET /manifests` | Batch manifest | Primary multi-file endpoint |
| `GET /batch-manifest` | Batch manifest (alias) | **Duplicate endpoint** alongside `/manifests` |
| `GET /file/<fileId>/manifest` | Per-file manifest | File-isolated lookup |
| `GET /file/<fileId>/chunk/<chunkId>` | Per-file chunk byte stream | Primary chunk transfer route |
| `GET /chunk/<chunkId>` | Legacy chunk byte stream | Fallback when `allowLegacyFallback == true` |
| `GET /peer` | Peer info / available chunks | Cooperative discovery |
| `POST /room/join` | HTTP room join | Parallel to WS join events |
| `POST /transfer/progress` | Progress report (HTTP) | **Dual path** alongside WS `TRANSFER_PROGRESS` |
| `POST /transfer/completed` | Completion report (HTTP) | **Dual path** alongside WS `TRANSFER_COMPLETED` |
| `GET /ws` | WebSocket upgrade | Signaling plane |

### C. WebSocket Messages (`lib/network/websocket_service.dart` ↔ `lib/network/local_server.dart`)

| Type | Emitted By | Handled in `LocalServer`? | Inconsistency / Note |
|---|---|---|---|
| `PEER_JOIN` | Client (auto on connect, `:43`) | **No explicit branch** | Duplicates `RECEIVER_JOINED` |
| `RECEIVER_JOINED` | Client (`:89`) | Yes (`local_server.dart:840`) | Server responds with `PEER_JOINED` / `TRANSFER_START` |
| `PEER_JOINED` | Server (`:810`) | Broadcast | Different name from client's `PEER_JOIN` / `RECEIVER_JOINED` |
| `RECEIVER_READY` | Client (`:107`) | Yes (`:862`) | Includes optional `availableStorageBytes` |
| `RECEIVER_FAILED` | Client (`:127`) | Yes (`:936`) | Sends **duplicate** `'errorMessage'` and `'error'` keys |
| `HEARTBEAT` | Client (every `5s`, `:52`) | **No explicit branch** | Sent unilaterally; no server pong/ACK |
| `CHUNK_AVAILABLE` | Client (`:141`) & Server (`:315`) | Broadcast | Cooperative swarm chunk advertisement |
| `TRANSFER_START` | Server (`:82, :823, :858, :881`) | Broadcast | Triggered from 4 different sites |
| `TRANSFER_PROGRESS` | Client (`:192`) & Server (`:271`) | Yes (`:885`) | Uses `speedMBps` (mixed casing vs `speedMbPerSec` in Dart) |
| `TRANSFER_COMPLETED` | Client (`:151` & `:206`) | Yes (`:912`) | **Two conflicting client methods:** `notifyTransferCompleted()` (no `peerId`, has `timestamp`) vs `sendCompleted()` (has `peerId`, no `timestamp`) |
| `TRANSFER_PAUSED` | Client (`:160`) | **No explicit branch** | No server state update/relay documented |
| `TRANSFER_RESUMED` | Client (`:168`) | **No explicit branch** | No server state update/relay documented |
| `TRANSFER_CANCELLED` | Client (`:176`) | **No explicit branch** | No server state update/relay documented |
| `TRANSFER_FAILED` | Client (`:214`) | **No explicit branch** | Distinct from `RECEIVER_FAILED` |

---

## 3. Data Structure Inventory

- `DiscoveryPacket` (`lib/discovery/discovery_packet.dart`): JSON map with optional `pin`, `roomId`, `peerId`, `ip`, `port`, `deviceName`, `platform`. No `protocolVersion` or `messageId`.
- `RoomSession` (`lib/room/room_manager.dart`): `roomId`, `pin` (6-digit `Random.secure()`), `hostPeerId`, `hostDeviceName`, `state` (`created`/`open`/`distributing`/`completed`/`expired`), `createdAt`, `joinedPeers`, `manifest`, `batchManifest`.
- `Manifest` / `BatchManifest` / `ChunkMeta` (`lib/models/`): `fileId`, `fileName`, `fileSize`, `fileSha256`, `chunkSize`, `chunkCount`, `chunks[{chunkId, offset, length, sha256}]`.
- `PeerInfo` (`lib/models/peer.dart`): `peerId`, `deviceName`, `platform`, `ip`, `httpPort`, `webSocketPort`, `availableChunks`, `connectionStatus`.
- `ChunkPersistenceManager` (`lib/file/chunk_persistence_manager.dart`): local checkpoint JSON (`fileId`, `fileName`, `fileSha256`, `fileSize`, `totalChunks`, `verifiedChunks`).

---

## 4. Confirmed Protocol Inconsistencies

1. **No protocol version field** on UDP packets, manifests, or WebSocket envelopes (only `/health` carries an app `version` string).
2. **Join event fragmentation:** `PEER_JOIN`, `RECEIVER_JOINED`, and `PEER_JOINED` overlap.
3. **Unhandled client WS events:** `HEARTBEAT`, `PEER_JOIN`, `TRANSFER_PAUSED`, `TRANSFER_RESUMED`, `TRANSFER_CANCELLED`, and `TRANSFER_FAILED` are emitted by `WebSocketService` with no explicit handler branches in `LocalServer`.
4. **Duplicate `TRANSFER_COMPLETED` builders:** `notifyTransferCompleted()` vs `sendCompleted()` produce inconsistent payloads.
5. **Duplicate error keys:** `RECEIVER_FAILED` emits both `error` and `errorMessage`.
6. **Duplicate HTTP batch manifest route:** `/manifests` and `/batch-manifest` both exist.
7. **Missing platform default bug:** `DiscoveryService.scanNearbyPeers()` (`:386`) falls back to `'android'` instead of `'unknown'` when `reply.platform` is null.
8. **No WebSocket reconnection / backoff:** `WebSocketService` immediately calls `disconnect()` on `onDone` / `onError`.
9. **No message ID / idempotency guard:** Retransmitted UDP/WS events rely on caller-side deduplication.
10. **PIN format convention mismatch:** `RoomManager.generatePin()` produces 6 digits; regression tests exercise 4-digit PINs (works because matching is string equality, but should be explicitly documented).

---

## 5. Minimal Versioning Recommendation

Introduce a **single optional, backward-compatible integer field** (`"proto": 1` or `"protocolVersion": 1`):

- **Phase 1 (Additive, non-breaking):**
  - Include `'protocolVersion': 1` on `DiscoveryPacket`, `/health`, `Manifest`/`BatchManifest`, and all `WebSocketService`/`LocalServer` JSON messages.
  - Treat missing `protocolVersion` as `1` (legacy compatible) so existing Android/Windows clients continue working seamlessly.
  - Log a clear warning (without disconnecting) if a peer reports a higher unsupported major version; reject cleanly with a typed `PROTOCOL_VERSION_MISMATCH` error only when a future breaking `v2` is introduced.
- **Overhead:** ~20 bytes per JSON control packet; **zero bytes** on raw HTTP chunk binary payloads.
- **No breaking changes** without a major version bump and explicit migration window.

---

## 6. Cross-Platform Compatibility Matrix

| Pair | Discovery (UDP/PIN) | HTTP / WS Transfer | Status |
|---|---|---|---|
| **Android ↔ Android** | Implemented | Implemented | Automated tests + previously used |
| **Android ↔ Windows** | Implemented & **fixed** (`8be3b87`) | Implemented | **Manually verified by user** (PIN both directions + Direct IP) |
| **Windows ↔ Windows** | Implemented | Implemented | Automated/local only — **unverified on 2 Windows machines** |
| **Android ↔ Linux** | Shared Dart code | Shared Dart code | **Unverified** (no `linux/` runner yet) |
| **Windows ↔ Linux** | Shared Dart code | Shared Dart code | **Unverified** (no `linux/` runner yet) |
| **Linux ↔ Linux** | Shared Dart code | Shared Dart code | **Unverified** (no `linux/` runner yet) |
| **macOS / iOS** | Shared Dart code (`ios/` present; no `macos/` runner) | Shared Dart code | **Unverified on Apple hardware** |

---

## 7. Existing Test Coverage & Missing Tests

- **Existing relevant tests:**
  - `test/discovery_packet_test.dart`
  - `test/hotspot_discovery_and_connection_test.dart`
  - `test/room_discovery_and_pin_join_regression_test.dart`
  - `test/windows_network_interface_selection_test.dart`
  - `test/websocket_service_test.dart`
  - `test/receiver_connection_and_http404_fix_test.dart`
  - `test/transfer_integrity_test.dart`
  - `test/p2p_transfer_engine_integration_test.dart`
  - `test/batch_p2p_network_integration_test.dart`
  - `test/background_transfer_resilience_test.dart`
- **Missing focused tests:**
  1. `protocolVersion` parsing, default-to-1 legacy compatibility, and mismatch handling.
  2. Invalid / malformed / truncated WebSocket JSON payloads and unknown message types.
  3. Duplicate event idempotency (`RECEIVER_JOINED`, `CHUNK_AVAILABLE`, `TRANSFER_COMPLETED`).
  4. `scanNearbyPeers()` defaulting missing `platform` to `'unknown'` (not `'android'`).
  5. WebSocket disconnect + reconnection behavior and heartbeat timeout detection.
  6. Cooperative multi-peer chunk forwarding end-to-end test (host → peer A → peer B).

---

## 8. Minimal Implementation Plan (Dependency Order)

1. **`docs/NETWORK_PROTOCOL.md` + `lib/protocol/protocol_constants.dart`:** Define `kProtocolVersion = 1`, canonical message type constants, and documented schemas (no behavior change).
2. **Additive versioning & `'unknown'` default fix:** Add optional `protocolVersion` (default `1` when absent) to `DiscoveryPacket`, `/health`, and `WebSocketService`; fix `scanNearbyPeers()` line 386 fallback `'android'` → `'unknown'`.
3. **Consolidate WS message helpers & handlers:** Add explicit no-op/ACK/state handlers for `HEARTBEAT`, `TRANSFER_PAUSED`, `TRANSFER_RESUMED`, `TRANSFER_CANCELLED`, `TRANSFER_FAILED` in `LocalServer`; keep legacy aliases (`error` + `errorMessage`, `/batch-manifest`) deprecated-but-working for backward compatibility.
4. **Focused protocol tests:** Cover version compatibility, malformed JSON, unknown types, duplicate events, and missing `platform` fallback.
5. **Optional follow-up branch:** WebSocket auto-reconnect with bounded exponential backoff.

---

## 9. Risks to Existing Android & Windows Functionality

- **Renaming existing message types or HTTP routes prematurely** would break mixed-version Android ↔ Windows sessions. Keep all current strings and routes working via additive versioning and alias support.
- **Strict rejection of missing `protocolVersion`** would break older APKs already installed on test devices. Always default absent version to `1`.
- **Changing `DiscoveryPacket` payload size significantly** is unnecessary — keep UDP datagrams small and single-packet (well under 1400-byte MTU).

---

## 10. Phase 4 Implementation Summary (`feature/protocol-standardization`, Uncommitted — Awaiting Review)

- Added `lib/protocol/protocol_constants.dart` (`kProtocolVersion = 1`, canonical action/event/error constants, `parseProtocolVersion`, `isSupportedProtocolVersion`).
- Added `docs/NETWORK_PROTOCOL.md` (canonical v1 specification + deferred WebSocket reconnect/backoff design).
- Added additive `protocolVersion: 1` (default `1` when omitted for legacy compatibility) to `DiscoveryPacket`, `GET /health`, and all outbound `WebSocketService` messages.
- Standardized `LocalServer` WebSocket handling: rejects explicit unsupported versions with `PROTOCOL_ERROR` (`PROTOCOL_VERSION_MISMATCH`), replies `HEARTBEAT_ACK` to `HEARTBEAT`, handles `PEER_JOIN` without overwriting `ConnectedReceiver`, supports canonical `errorMessage` + legacy `error` on `RECEIVER_FAILED`/`TRANSFER_FAILED`, safely handles `TRANSFER_PAUSED`/`RESUMED`/`CANCELLED`, responds `MALFORMED_MESSAGE` on invalid JSON, and defaults unknown peer platform to `DevicePlatform.Unknown`.
- Fixed `DiscoveryService.scanNearbyPeers()` fallback from `'android'` → `'unknown'`.
- Unified `WebSocketService.sendCompleted()` to delegate to `notifyTransferCompleted(peerId:, fileId:)`.
- Added 8 focused tests in `test/protocol_standardization_test.dart` (311/311 total tests passing across 47 files).
