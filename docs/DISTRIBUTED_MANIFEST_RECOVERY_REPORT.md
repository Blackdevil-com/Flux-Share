# FluxShare — Phase 13: Distributed Manifest Replication & Host-Disconnection Recovery Report

**Date:** 2026-12-29  
**Branch:** `feature/distributed-manifest-recovery`  
**Base Commit:** `3a4b47872e970967bfaf927f53afc903eb86e337` (`feature/chunk-write-optimization`)  
**Scope:** Two new self-contained transfer modules (`ManifestReplicationService`, `HostRecoveryCoordinator`) + deterministic loopback recovery integration tests. Zero changes to Protocol v1 message schemas, `LocalServer`, `TransferEngine`, UCB1, AIMD, RoundRobin, chunk format, UI, or uncommitted `[DEVICE_IDENTITY]` instrumentation.

---

## 1. Architecture Audit & Existing Gaps

- **Already present in Protocol v1 / `LocalServer`:**
  - `GET /file/<fileId>/manifest` serves any registered file manifest.
  - `GET /peer` already returns both `availableChunks` and `availableChunksByFile`.
  - `GET /file/<fileId>/chunk/<chunkId>` serves verified chunks from disk.
  - `TransferEngine._finalizeTransferGate()` runs the 3-tier SHA-256 integrity gate locally without requiring the original host.
- **Identified gaps:**
  1. No validated peer-to-peer manifest replication or compatibility checker to reject stale/incompatible manifests.
  2. Late-joining receivers missed earlier `CHUNK_AVAILABLE` broadcasts with no HTTP pull-sync helper against `GET /peer`.
  3. No deterministic host-loss detector, coordinator election, or explicit `unrecoverableChunks` assessment.

---

## 2. Recovery Architecture Implemented

### P0 — `ManifestReplicationService` (`lib/transfer/manifest_replication_service.dart`)
- `validateManifest(Manifest)`: verifies non-empty `fileId`/`fileName`/`fileSha256`, `fileSize >= 0`, `chunkSize > 0`, `chunkCount == chunks.length`, non-duplicate in-bounds chunk IDs, contiguous offsets summing exactly to `fileSize`, and non-empty per-chunk SHA-256 hashes.
- `areManifestsCompatible(existing, incoming)`: enforces exact `fileId`, `fileSize`, `chunkSize`, `chunkCount`, and case-insensitive `fileSha256` match so stale/incompatible manifests are rejected.
- `fetchManifestFromPeer(...)`: fetches `GET /file/<fileId>/manifest` from a surviving peer, validates structure, and rejects incompatible replacements.
- `replicateToLocalServer(...)`: validates and registers the manifest + backing file on a surviving receiver's `LocalServer`.

### P1 — Chunk Availability Synchronization
- `syncPeerChunkAvailability(...)`: queries a surviving peer's existing **`GET /peer`** endpoint (zero `LocalServer` or Protocol v1 schema changes required!), validates chunk bounds `0 <= id < manifest.chunkCount`, and updates both `PeerInfo` and `PeerManager`. Marks unreachable peers `disconnected` safely without throwing.

### P2 & P3 — `HostRecoveryCoordinator` (`lib/transfer/host_recovery_coordinator.dart`)
- **Host-loss threshold:** Distinguishes transient errors from confirmed host loss (`hostLossThreshold = 3` consecutive failures; cleared by `recordHostHealthy()`).
- **Deterministic coordinator election (no split-brain):** Among surviving connected peers (excluding the dead original host), selects the peer with the **highest verified chunk count**, tie-broken by lexicographically smallest `peerId`.
- **Explicit unrecoverability:** `assessRecoverability(...)` computes `recoverableChunks` and `unrecoverableChunks`; if any required chunk is absent from every surviving peer, `canRecover` is `false` and `beginRecovery()` refuses to proceed so incomplete transfers are never falsely marked complete.
- **Bounded retries:** Caps recovery transitions at `maxRecoveryAttempts = 5` to prevent endless loops.

---

## 3. Protocol Compatibility

**Zero breaking changes.** All replication and availability synchronization reuse existing Protocol v1 HTTP endpoints (`GET /file/<fileId>/manifest`, `GET /peer`, `GET /file/<fileId>/chunk/<chunkId>`).

---

## 4. Remaining Limitations

- Full UI-driven automatic host-loss failover (wiring `HostRecoveryCoordinator` and `ManifestReplicationService` directly into `ReceiveFileScreen` / `TransferEngine` when a live host drops) is deferred to a follow-up UI/session integration task.
- Recovery cannot succeed when no surviving peer owns a required missing chunk — `assessRecoverability` reports `unrecoverableChunks` explicitly.
- Physical multi-device LAN validation (`HOST -> A -> B` with real Wi-Fi disconnect) remains pending hardware testbed execution.

---

## 5. Validation Results

- `dart format`: clean on `lib/transfer/manifest_replication_service.dart`, `lib/transfer/host_recovery_coordinator.dart`, and `test/distributed_manifest_recovery_test.dart`.
- Focused recovery tests (`test/distributed_manifest_recovery_test.dart`): **5 / 5 passed** (including real 3-node loopback `HOST -> A -> (host stop) -> B`).
- Full Flutter test suite (`flutter test --no-pub --reporter compact`, 54 files): **376 / 376 passed**.
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **69 infos** (70 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`3.0s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`8.7s`).
- `pubspec.lock`: **unchanged**.
