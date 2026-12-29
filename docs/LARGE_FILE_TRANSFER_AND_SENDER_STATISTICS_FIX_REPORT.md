# FluxShare — 800 MB Large-File Transfer Investigation & Sender Statistics Fix Report

**Branch:** `fix/ucb1-and-sender-pause`  
**Base Commit:** `179ed126c8a6a95a2062e37486c9c700c3776a49`  
**Date:** 2026-12-29

## 1. Large-File Matrix Results (Real `ManifestService` + `LocalServer` + `P2PHttpClient` + `TransferEngine`)

Executed via [large_file_800mb_investigation_test.dart](file:///d:/Projects/Flux%20Share/test/large_file_800mb_investigation_test.dart) using deterministic files, integer-safe offset/chunk checks, real HTTP manifest retrieval, real chunk serving, and full whole-file SHA-256 verification:

| Size | Exact Bytes | Chunk Size | Chunks | Manifest JSON Bytes | Scheduler | Workers | Elapsed | Result |
|---|---:|---:|---:|---:|---|---:|---:|---|
| 100 MB | 104,857,600 | 1 MB | 100 | 12,815 | `sequential` | 4 | 4.1s | **PASS** |
| 150 MB | 157,298,745 | 2 MB | 76 | 9,817 | `sequential` | 4 | 12.6s | **PASS** |
| 150 MB | 157,298,745 | 2 MB | 76 | 9,817 | `ucb1` | 4 | 4.5s | **PASS** |
| 200 MB | 209,715,200 | 2 MB | 100 | 12,868 | `sequential` | 4 | 5.5s | **PASS** |
| 300 MB | 314,572,800 | 2 MB | 150 | 19,268 | `sequential` | 4 | 8.1s | **PASS** |
| 500 MB | 524,288,000 | 2 MB | 250 | 32,068 | `sequential` | 4 | 13.3s | **PASS** |
| 800 MB | 838,915,121 | 4 MB | 201 | 25,820 | `sequential` | 4 | 41.1s | **PASS** |
| 800 MB | 838,915,121 | 4 MB | 201 | 25,820 | `ucb1` | 4 | 26.3s | **PASS** |
| 850 MB | 891,290,377 | 4 MB | 213 | 27,358 | `ucb1` | 4 | 48.2s | **PASS** |

### Key Findings on the `HTTP 404: No active batch` Failure
- **No manifest size/truncation limit:** The 800 MB manifest JSON is only **25,820 bytes** (smaller than the 500 MB manifest's 32,068 bytes because `selectAdaptiveChunkSize` switches from 2 MB to 4 MB chunks above 500 MB).
- **No chunk indexing or offset bug:** All chunk IDs, offsets, and final partial chunks matched exactly across 100 MB → 850 MB.
- **No `4 MB` chunk or UCB1 scheduler bug:** 800 MB sequential (41.1s), 800 MB UCB1 (26.3s), and 850 MB UCB1 (48.2s) all completed with zero HTTP 404 errors and exact SHA-256 verification.
- **Exact HTTP 404 response source identified:** The literal string `'No active batch'` is returned by `LocalServer`'s legacy `GET /chunk/<chunkId>` endpoint ([local_server.dart:603](file:///d:/Projects/Flux%20Share/lib/network/local_server.dart#L603)) **only** when `_activeBatchId == null` after `GET /file/<fileId>/chunk/<chunkId>` already returned 404 and `ChunkDownloader` fell back because `allowLegacyFallback == true` for single-file batches.
- **Diagnostic logging added** (`[FluxShare-Batch]`):
  - `[CHUNK_404]` in [chunk_downloader.dart](file:///d:/Projects/Flux%20Share/lib/transfer/chunk_downloader.dart) (peer, fileId, chunkId, legacyFallback, response body)
  - `[RX_COMPLETE]` in [batch_transfer_coordinator.dart](file:///d:/Projects/Flux%20Share/lib/transfer/batch_transfer_coordinator.dart) (batchId, peerId, verified bytes, elapsedMs, avgSpeedMbPerSec)
  - `[TX_COMPLETE_ACK]` in [transfer_session_manager.dart](file:///d:/Projects/Flux%20Share/lib/transfer/transfer_session_manager.dart) (sessionId, peerId, fileId, bytes, rxDurationMs, rxAvgSpeed)

## 2. Sender-Side Duration & Average Speed Fix

- **Root cause:** Receiver-side `BatchTransferCoordinator` previously sent `TRANSFER_COMPLETED` without authoritative `durationMs`, `elapsedSeconds`, `bytesTransferred`, or `averageSpeedMbPerSec`, so the host calculated duration from its own `startHostSession()` clock (which can differ from actual receiver download time and include pre-accept waiting).
- **Fix:**
  - `BatchTransferCoordinator` now tracks active (non-paused) batch duration (`_batchStartedAt`, `_pausedAt`, `_totalPausedDuration`) and sends `bytesTransferred`, `totalBytes`, `durationMs`, `elapsedSeconds`, and `averageSpeedMbPerSec` in `TRANSFER_COMPLETED`.
  - `TransferSessionManager` adopts the receiver's confirmed `durationMs` / `elapsedSeconds` / `averageSpeedMbPerSec` on completion (falling back to its own active elapsed timer if an older peer omits those fields), preserving receiver-side statistics untouched.

## 3. Limitations & Next Step

- All 100 MB–850 MB tests above ran over **loopback HTTP on Windows** (not physical Android ↔ Windows Wi-Fi).
- `lib/network/local_server.dart` retains the uncommitted `[DEVICE_IDENTITY]` diagnostic logs and was left untouched.
- If a real-device 800 MB transfer still fails on freshly built binaries, the new `[FluxShare-Batch]` logs (`[CHUNK_404]`, `[RX_COMPLETE]`, `[TX_COMPLETE_ACK]`) will pinpoint the exact millisecond and cause on the host/receiver.
