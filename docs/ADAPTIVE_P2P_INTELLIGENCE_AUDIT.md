# FluxShare Phase 7 — Adaptive P2P Intelligence Audit

**Date:** 2026-12-29  
**Audited Branch:** `feature/macos-ios-support`  
**Audited Commit SHA:** `3df34eb71968b67384c997eb62f9281782975108`  
**Mode:** Read-only research & systems audit — zero production code modified, nothing committed or pushed.

---

## 1. Executive Status Matrix

| Capability | Status | Exact Source Evidence |
|---|---|---|
| Single-source parallel HTTP chunk transfer | **IMPLEMENTED AND VERIFIED** | `lib/transfer/transfer_engine.dart`, `transfer_worker.dart`, `chunk_downloader.dart` (334/334 tests + Android↔Windows live transfers) |
| 3-tier integrity gate (exists, size, whole-file SHA-256) | **IMPLEMENTED AND VERIFIED** | `transfer_engine.dart:460–495` |
| Persistent chunk checkpoints & resume | **IMPLEMENTED AND VERIFIED** *(limited coverage)* | `transfer_engine.dart:184–203, 357–364`, `chunk_persistence_manager.dart` |
| RoundRobin scheduler | **IMPLEMENTED AND VERIFIED** | `lib/scheduler/round_robin_scheduler.dart:6–30` |
| UCB1 adaptive scheduler | **IMPLEMENTED BUT NOT VERIFIED** *(against real multi-peer asymmetry)* | `lib/scheduler/ucb1_adaptive_scheduler.dart:21–158`, wired via `receive_file_screen.dart:669` |
| AIMD per-peer concurrency (`PeerConcurrencyManager`) | **IMPLEMENTED AND VERIFIED** *(unit level)* | `lib/transfer/peer_concurrency_manager.dart:24–107` |
| Cooperative peer-to-peer chunk forwarding (**server side**) | **IMPLEMENTED BUT NOT VERIFIED** | `local_server.dart:309–316, 442–597` (`markChunkAvailable`, `GET /file/<id>/chunk/<id>`) |
| Cooperative peer-to-peer chunk forwarding (**live swarm ingestion**) | **PARTIALLY IMPLEMENTED (GAP!)** | **Zero callers** in `lib/` invoke `PeerManager.addPeerChunk()` or update `swarmPeers` from incoming `CHUNK_AVAILABLE` WS events |
| Late-joining receiver from surviving peers | **NOT IMPLEMENTED** *(host-only today)* | Host serves chunks; no receiver-to-receiver discovery wiring in `TransferEngine` |
| Host disconnection recovery / coordinator failover | **NOT IMPLEMENTED** | `RoomSession` exists only on original host (`room_manager.dart:56`) |
| Controlled multi-peer research benchmark harness | **RECOMMENDED FUTURE WORK** | Unit-level metrics & CSV export exist (`metrics_collector.dart`), no automated multi-peer comparison runner |

---

## 2. Complete Transfer Execution Flow (Actual Code Path)

1. **Host setup:** `RoomManager.createRoom()` (`room_manager.dart:69`) generates 6-digit PIN + `roomId`; `DiscoveryService.startRoomHost()` binds UDP `8888`; `LocalServer.start()` binds Shelf HTTP/WS on `0.0.0.0:<port>`.
2. **Receiver join:** `DiscoveryService.discoverRoomResult()` (or Direct IP) → `GET /health` (`protocolVersion: 1`) → `GET /manifests` / `/manifest` → WebSocket `ws://<host>:<port>/ws` → `RECEIVER_JOINED` / `RECEIVER_READY`.
3. **Engine initialization (`receive_file_screen.dart:669` → `TransferEngine`):**
   - Scheduler instantiated via `AppSettings.createConfiguredScheduler()` (defaults to `'round-robin'`).
   - Storage pre-check via `StorageDiagnosticsService().checkAvailableStorage()` (`transfer_engine.dart:164`).
   - Destination file preallocated via `ChunkWriterSession.open()` (`chunk_manager.dart:48`).
   - Checkpoint loaded from `ChunkPersistenceManager().loadCheckpoint()` (`transfer_engine.dart:184`).
   - Spawns `concurrentWorkers` (default `5`) `TransferWorker` loops sharing one pooled `ChunkDownloader` (`HttpClient`, `maxConnectionsPerHost = 10`).
4. **Work selection (`TransferEngine._selectNextWork`, `:241–305`):**
   - Filters `ChunkState.missing` minus `ReservationManager.isReserved(id)`.
   - Filters `swarmPeers` via `PeerConcurrencyManager.filterAvailableCandidates()`.
   - Calls `scheduler.schedule(missingChunks, candidates, coordinatorPeerId)`.
   - Atomically reserves via `ReservationManager.tryReserve(targetChunkId, workerId)` (30s lease, renewed every 5s in `TransferWorker:103`).
5. **Download, verify & write (`ChunkDownloader.downloadChunk`, `chunk_downloader.dart:61–269`):**
   - Streams HTTP body into `List<List<int>> chunkBuffers`, hashing in-flight via `sha256.startChunkedConversion()` on the main isolate.
   - Verifies exact byte length and chunk SHA-256 **before** calling `writerSession.writeVerifiedChunk(offset, chunkBuffers)`.
6. **Commit & announce (`TransferEngine._handleChunkSuccess`, `:308–379`):**
   - Marks `ChunkState.completed`, calls `PeerConcurrencyManager.markRequestSuccess()`, `scheduler.recordTransferResult()`, saves checkpoint asynchronously, calls `localServer.markChunkAvailable()`, and broadcasts `CHUNK_AVAILABLE` over WS.
7. **Completion (`TransferEngine._finalizeTransferGate`, `:460–510`):**
   - Stops workers, closes writer, checks Tier 1 (exists), Tier 2 (size), Tier 3 (re-reads whole file from disk for SHA-256), deletes checkpoint, sends `TRANSFER_COMPLETED`.

---

## 3. RoundRobin Scheduler Audit (`lib/scheduler/round_robin_scheduler.dart`)

- **Mechanism (`:6–30`):** Deterministic circular cursor `_cursor` picking the next non-disconnected candidate holding any missing chunk; base `ChunkScheduler.schedule()` picks the first matching `chunkId`.
- **Strengths:** Simple, zero overhead, fair across homogeneous peers, no starvation.
- **Weaknesses:**
  - Completely ignores peer throughput, RTT, and failure rate (a single slow peer gets equal share of chunks, becoming a straggler bottleneck).
  - Unweighted cursor rotation can stall when holding peers have sparse chunk overlap.
  - Because `swarmPeers` currently holds only the host in live transfers (see §6), RoundRobin behaves identically to single-source scheduling in practice until cooperative WS ingestion is wired.
- **Severity:** Low (intended baseline; keep as control baseline for research experiments).

---

## 4. UCB1 Adaptive Scheduler Audit (`lib/scheduler/ucb1_adaptive_scheduler.dart`)

- **Actual formula (`:43–55`):** `meanReward + c * sqrt(ln(N) / n_i)` with:
  - `explorationConstant = 1.41421356` (`sqrt(2)`) — *note doc drift: `IMPLEMENTATION_AUDIT.md` claims `1.0`, `EXPERIMENTAL_EVALUATION.md` claims `2.0`*.
  - `referenceThroughputMbPerSec = 40.0` (normalization ceiling, `:31`).
  - `failurePenalty = 0.0` (`:32`).
  - Unseen peers return `double.infinity` (`:45`).
- **Confirmed Mathematical & Implementation Gaps:**
  1. **No non-stationarity / sliding window (HIGH):** `_stats` accumulates all observations forever. A peer that starts fast and moves behind a wall retains an inflated `meanReward` indefinitely.
  2. **Hard-coded 40 MB/s normalization ceiling (MEDIUM):** On 2.4 GHz Wi-Fi / hotspot links (2–8 MB/s), rewards cluster in `[0.05, 0.20]`, making the exploration term dominate exploitation excessively.
  3. **Uniform failure penalty & `Duration.zero` (HIGH):** `TransferEngine._handleChunkFailure()` (`:410`) passes `duration: Duration.zero` and `bytesTransferred: 0` for every failure. A 5-second connection timeout, HTTP 404, and SHA-256 mismatch all record identical reward `0.0` and increment `observations` identically.
  4. **Unbounded cold-start preemption (LOW/MEDIUM):** Any newly joined peer returns `double.infinity`, preempting proven fast peers immediately even when only 1–2 chunks remain.
  5. **No cross-session persistence (LOW):** `AppSettings.createConfiguredScheduler()` constructs a fresh instance per transfer.

---

## 5. AIMD Peer Concurrency Audit (`lib/transfer/peer_concurrency_manager.dart`)

- **Actual parameters (`:14, :31–36`):**
  - Initial `allowedConcurrency = 2` (despite `TransferEngine.concurrentWorkers = 5`).
  - `minConcurrency = 1`, `maxConcurrency = 8`.
  - Additive Increase: `+1` after `2` consecutive successes (`:79–82`).
  - Multiplicative Decrease: `max(minConcurrency, allowedConcurrency ~/ 2)` on **any** failure (`:92`).
  - Cooldown: **`10 seconds`** after `3` consecutive failures (`:34–35, :95–98`).
- **Findings:**
  1. **Not congestion-aware (MEDIUM):** Adapts only to binary success/failure, not RTT/latency/throughput slope. Non-congestion errors (HTTP 404, SHA-256 mismatch) falsely halve concurrency.
  2. **Single-host cooldown stall (HIGH):** With only 1 host, 3 consecutive transient errors trigger a full `10s` transfer stall while all 5 workers spin-sleep at `40 ms` (`transfer_worker.dart:94`).
  3. **Under-utilized initial ramp (MEDIUM):** Single-source transfers start at `2` in-flight chunks instead of utilizing available workers immediately.

---

## 6. Cooperative Peer Distribution, Late Joiners & Host Failure (CRITICAL)

- **Server-side serving is IMPLEMENTED:** `LocalServer.markChunkAvailable()` updates `_verifiedChunksByFile`, broadcasts `CHUNK_AVAILABLE`, and serves verified chunks over `GET /file/<fileId>/chunk/<chunkId>` (`local_server.dart:309–316, 442–597`).
- **Client-side live ingestion is MISSING (CRITICAL GAP):**
  - Full-repo search confirms **zero callers** in `lib/` invoke `PeerManager.addPeerChunk()` (`peer_manager.dart:49`) or `PeerManager.updatePeerChunks()` (`peer_manager.dart:39`).
  - Neither `TransferEngine` nor `receive_file_screen.dart` listens to incoming `CHUNK_AVAILABLE` WS events to add peer chunks to `swarmPeers`.
  - **Consequence:** Even though peers advertise verified chunks, downloading receivers **never learn about chunks held by peer receivers during a live session**.
- **Late-joining receivers:** Can fetch missing chunks from the host (and resume from local checkpoint), **cannot** currently pull missing chunks from surviving receivers without wiring `CHUNK_AVAILABLE` + peer-list discovery into `TransferEngine`.
- **Host disconnection recovery:** **Not implemented.** `RoomSession` exists solely in the host's `RoomManager`. If the host disappears, there is no distributed manifest replication, peer-list gossip, or coordinator failover.
- **Duplicate prevention:** **Strong within a single receiver** (`ReservationManager.tryReserve()` + atomic lease renewal).

---

## 7. Performance & Scalability Bottlenecks

| Rank | Bottleneck | Location | Technical Impact |
|---|---|---|---|
| **1** | **Missing live `CHUNK_AVAILABLE` swarm wiring** | `transfer_engine.dart` / `receive_file_screen.dart` | Disables true O(log N) cooperative scaling; host carries 100% upload load for 3/5/10 receivers! |
| **2** | **Per-chunk `flush()` + uncoalesced buffer loop** | `lib/file/chunk_manager.dart:61–83` | Serializes NTFS/ext4 `fsync` barriers on one global FIFO `_writeQueue` after every chunk. |
| **3** | **Double SHA-256 on main isolate** | `chunk_downloader.dart:84` + `transfer_engine.dart:481` | Pure-Dart SHA-256 runs once in-flight and again across the entire file on disk at completion. |
| **4** | **`allowedConcurrency = 2` initial cap + `40 ms` idle poll** | `peer_concurrency_manager.dart:14` + `transfer_worker.dart:94` | Delays saturation of single-source links. |
| **5** | **Debug JIT overhead** | Test binary | Debug-mode `package:crypto` & `debugPrint` significantly understate Release AOT throughput. |

---

## 8. Research Benchmarking Methodology (Recommended)

**Baselines to compare under identical Release builds & network conditions (repeat 3–5 runs each):**
1. Single-source (`SenderOnly`, 1 worker).
2. Parallel host-to-receiver (`SenderOnly`, 5 workers).
3. Cooperative P2P + `RoundRobinScheduler`.
4. Cooperative P2P + `UCB1AdaptiveScheduler` (current vs. discounted/adaptive-ceiling).
5. Fixed concurrency (`k = 4`) vs. AIMD concurrency.

**Core metrics (CSV/JSON):** total completion time, aggregate goodput (MB/s), sender upload ratio (`senderBytes / (N * fileSize)`), peer forwarding share, retry/failure count, recovery time after peer disconnect, and late-joiner completion time.

---

## 9. Missing Test Coverage

1. **End-to-end cooperative forwarding test:** Host → Receiver A → Receiver B proving Receiver B fetches ≥1 chunk from Receiver A (not Host).
2. **UCB1 non-stationarity & failure-differentiation tests:** fast peer degrades mid-transfer; timeout vs. HTTP 404 vs. hash mismatch.
3. **AIMD single-host cooldown stall test** and latency-aware adaptation test.
4. **Host disconnection & surviving-peer recovery test.**
5. **Late-joining receiver pulling missing chunks from surviving receivers.**
6. **Multi-peer Release benchmark harness** (2, 4, 6 peers; symmetric & asymmetric speeds).

---

## 10. Prioritized Implementation Roadmap

1. **P0 — Wire Live Cooperative Forwarding:** Subscribe `TransferEngine` (or session coordinator) to incoming `CHUNK_AVAILABLE` WS events and peer-list updates so `swarmPeers` dynamically tracks verified chunks on every receiver. Add an end-to-end 3-peer test (Host → A → B).
2. **P1 — Upgrade `UCB1AdaptiveScheduler`:** Add discounted/sliding-window rewards for non-stationarity, adaptive throughput normalization (relative to observed max rather than hard-coded 40 MB/s), distinct failure/timeout penalties, and reconcile docs (`c = sqrt(2)`).
3. **P2 — Refine `PeerConcurrencyManager` (AIMD):** Distinguish congestion/timeout failures from non-congestion errors (404/hash mismatch), avoid full 10s stall on single-source sessions, and evaluate initial concurrency.
4. **P3 — Optimize Disk I/O:** Coalesce chunk buffers (`BytesBuilder(copy: false)`) and flush periodically instead of per-chunk in `ChunkWriterSession`.
5. **P4 — Distributed Late-Joiner & Host-Disconnect Recovery:** Replicate manifest + peer chunk table across receivers so surviving peers can serve late joiners if the host leaves.
6. **P5 — Reproducible Research Benchmark Suite:** Automated Release-mode CSV/JSON benchmark comparing all 5 baselines above.
