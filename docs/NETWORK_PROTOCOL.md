# FluxShare Network Protocol Specification (v1)

**Protocol Version:** `1` (`kProtocolVersion` in `lib/protocol/protocol_constants.dart`)  
**Scope:** Offline local-network P2P discovery, signaling, and chunk transfer across Android, iOS, Windows, Linux, and macOS.

---

## 1. Versioning & Backward Compatibility

Every control/discovery message includes an optional integer field:

```json
"protocolVersion": 1
```

- **Missing `protocolVersion`:** Treated as version `1` (legacy compatible with earlier Android/Windows builds).
- **Explicit `protocolVersion: 1`:** Accepted as compatible.
- **Explicit unsupported value** (e.g. `0`, `2`, `-1`, `"abc"`): Rejected safely with `PROTOCOL_VERSION_MISMATCH` on WebSocket or ignored on UDP discovery — never silently accepted.
- **Raw HTTP chunk bodies:** Zero framing overhead (`protocolVersion` is never prepended to binary chunk streams).

---

## 2. Discovery Plane (UDP Port `8888`)

All datagrams are single-packet UTF-8 JSON objects matching `DiscoveryPacket`:

| `action` | Direction | Fields |
|---|---|---|
| `DISCOVER_ROOM` | Receiver → Host | `protocolVersion`, `action`, `pin` |
| `ROOM_FOUND` | Host → Receiver (sent ×2) | `protocolVersion`, `action`, `pin`, `roomId`, `ip`, `port`, `deviceName` |
| `PEER_DISCOVERY` | Scanner → LAN | `protocolVersion`, `action` |
| `PEER_ANNOUNCE` | Peer → Scanner | `protocolVersion`, `action`, `peerId`, `deviceName`, `platform`, `ip`, `port` |

- **Platform fallback:** Missing `platform` in `PEER_ANNOUNCE` resolves to `'unknown'` (never `'android'`).
- **PIN format:** `RoomManager.generatePin()` generates 6-digit PINs (`Random.secure()`); discovery compares `pin` by exact string equality so existing 4-digit test PINs remain compatible.

---

## 3. Control / Signaling Plane (`ws://<host>:<port>/ws`)

| `type` | Sender | Purpose / Server Behavior |
|---|---|---|
| `PEER_JOIN` | Client | Legacy lightweight join sent on socket open; accepted cleanly (no duplicate receiver record). |
| `RECEIVER_JOINED` | Client | Primary room join with `peerId`, `deviceName`, `platform`, optional `ip`, `sessionId`. |
| `PEER_JOINED` | Server | Broadcast notifying swarm of peer arrival. |
| `RECEIVER_READY` | Client | Declares receiver verified manifest and storage; includes optional `availableStorageBytes`. |
| `RECEIVER_FAILED` | Client | Reports join/prep failure. Emits canonical `errorMessage` (plus deprecated legacy alias `error`). |
| `HEARTBEAT` | Client (5s) | Keep-alive; server responds with `HEARTBEAT_ACK` (`protocolVersion`, `timestamp`). |
| `TRANSFER_START` | Server | Broadcasts authorized transfer start for `sessionId`. |
| `TRANSFER_PROGRESS` | Client / Server | Progress snapshot (`peerId`, `fileId`, `progress`, `bytesTransferred`, `speedMBps`, `chunksCompleted`, `totalChunks`, `timeRemainingSeconds`). |
| `TRANSFER_COMPLETED` | Client | Signals verified completion. Canonical payload includes `peerId`, `fileId`, `timestamp`. |
| `TRANSFER_PAUSED` | Client | Notifies host of paused transfer state (relayed/acknowledged safely). |
| `TRANSFER_RESUMED` | Client | Notifies host of resumed transfer state. |
| `TRANSFER_CANCELLED` | Client | Notifies host of user cancellation. |
| `TRANSFER_FAILED` | Client | Notifies host of transfer-phase failure (`peerId`, `fileId`, `errorMessage`). |
| `CHUNK_AVAILABLE` | Client / Server | Cooperative swarm advertisement for a verified chunk (`chunkId`, optional `fileId`). |
| `PROTOCOL_ERROR` | Server | Typed error envelope (`code`, `message`, `protocolVersion`). |

### Error Envelope

```json
{
  "type": "PROTOCOL_ERROR",
  "protocolVersion": 1,
  "code": "PROTOCOL_VERSION_MISMATCH",
  "message": "Unsupported protocolVersion: 2 (supported: 1)",
  "timestamp": 1700000000000
}
```

Standard codes: `PROTOCOL_VERSION_MISMATCH`, `MALFORMED_MESSAGE`, `UNKNOWN_EVENT`.

---

## 4. Data Plane (HTTP)

| Route | Purpose |
|---|---|
| `GET /health` | Reachability, `peerId`, `deviceName`, `platform`, app `version`, `protocolVersion: 1` |
| `GET /manifest` | Legacy single-file manifest |
| `GET /manifests` | Canonical batch manifest endpoint |
| `GET /batch-manifest` | Deprecated alias for `/manifests` (preserved for backward compatibility) |
| `GET /file/<fileId>/manifest` | Per-file manifest |
| `GET /file/<fileId>/chunk/<chunkId>` | Primary chunk byte stream (binary) |
| `GET /chunk/<chunkId>` | Legacy chunk byte stream |
| `GET /peer` | Peer info & available chunk list |
| `POST /room/join`, `/transfer/progress`, `/transfer/completed` | Legacy HTTP control fallbacks (preserved) |

---

## 5. WebSocket Reconnect Strategy (Deferred Follow-Up)

`WebSocketService` currently calls `disconnect()` immediately on `onDone` / `onError`. Automatic reconnection is intentionally deferred to a dedicated follow-up branch so session-idempotency and duplicate-peer guards can be tested thoroughly.

**Recommended design for follow-up:**
- Bounded exponential backoff: `500 ms → 1s → 2s → 4s → 8s` (max `5` attempts, jitter ±20%).
- Re-send `RECEIVER_JOINED` using the same `peerId` + `sessionId` (server upserts by `peerId` without duplicating entries).
- Cancel reconnect loop immediately on explicit `disconnect()` or `TRANSFER_CANCELLED`.
