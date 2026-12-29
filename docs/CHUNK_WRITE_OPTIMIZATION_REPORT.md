# FluxShare — Phase 12: Chunk Write Optimization Report

**Date:** 2026-12-29  
**Branch:** `feature/chunk-write-optimization`  
**Base Commit:** `2bdfa2d185f664de02bbdca8bad19d05cfacd56a` (`feature/aimd-refinement`)  
**Scope:** Minimal, safe optimization in `lib/file/chunk_manager.dart` + `pause()` flush in `lib/transfer/transfer_engine.dart`. Chunk size, chunk format, Protocol v1, SHA-256 verification, checkpoints, UCB1, AIMD, cooperative forwarding, and UI are untouched.

---

## 1. Original Write-Path Architecture

1. `TransferWorker` downloads a chunk and passes `writerSession` (`ChunkWriterSession`) to `ChunkDownloader.downloadChunk()`.
2. `ChunkWriterSession` serializes all writes onto a single `_writeQueue` (`Future<void>`) backed by a single `RandomAccessFile` opened in `open()`.
3. Both `writeVerifiedChunk(offset, buffers)` and `writeChunk(offset, bytes)` performed:
   - `await _raf!.setPosition(offset);`
   - `await _raf!.writeFrom(...);`
   - **`await _raf!.flush();`** (forced storage flush barrier on **every single chunk**!)
4. `TransferEngine._finalizeTransferGate()` stops workers, calls `await _writerSession.close()`, and then runs the 3-tier integrity gate (exists -> exact length -> whole-file SHA-256) before deleting the checkpoint.

## 2. Identified Bottlenecks

- **Per-chunk `fsync` serialization:** Calling `raf.flush()` on every chunk inside the shared `_writeQueue` stalled **all** concurrent workers for the duration of a physical storage flush on every chunk completion.
- **Duplicate queue code:** `writeVerifiedChunk` and `writeChunk` duplicated identical `_writeQueue` chaining logic.
- **No explicit `flush()` on pause:** `TransferEngine.pause()` paused workers without explicitly flushing pending dirty writes.

## 3. Changes Implemented & Rationale

- **`lib/file/chunk_manager.dart`:**
  - Added configurable `flushEveryNChunks` (default `8`, validated `>= 1`; `1` restores strict per-chunk flushing).
  - Consolidated `writeVerifiedChunk` and `writeChunk` onto a shared `_enqueueWrite(offset, buffers)` helper.
  - Replaced unconditional per-chunk `raf.flush()` with periodic flushing every `flushEveryNChunks` writes.
  - Added explicit `Future<void> flush()` (no-op when clean or closed).
  - Guaranteed final `truncate` (optional) + `flush` + `close` in `ChunkWriterSession.close()`.
  - Added read-only observability getters: `isOpen`, `totalWrites`, `totalFlushes`, `writesSinceFlush`.
- **`lib/transfer/transfer_engine.dart`:**
  - Added `unawaited(_writerSession.flush());` in `pause()` so paused transfers immediately flush dirty OS writes.

## 4. Flush / Durability Behavior (Before vs. After)

| Lifecycle Point | Before | After |
|---|---|---|
| `open()` | Flush after `truncate` | Unchanged (1 flush) |
| Each chunk write | `raf.flush()` **every chunk** | `raf.flush()` **every 8th chunk** (configurable via `flushEveryNChunks`) |
| Cooperative read after write | Reads OS page cache | Unchanged — `writeFrom()` completes before write resolves, so OS page cache is immediately visible |
| `pause()` | No explicit flush | Explicitly calls `unawaited(_writerSession.flush())` |
| `close()` (before 3-tier SHA-256 gate & checkpoint deletion) | Drains queue + truncate + flush + close | Unchanged (guaranteed final flush) |

For a 20-chunk transfer, `ChunkWriterSession` now executes **4** flushes (`open`, #8, #16, `close`) instead of **22** (`open`, #1–#20, `close`).

## 5. Deferred Optimizations

- **In-memory write coalescing / batching buffer:** Deferred intentionally. Buffering multi-megabyte chunks in RAM risks OOM on lower-memory Android devices and delays cooperative chunk forwarding visibility on disk without measured evidence justifying the added complexity.
- **Legacy `http_client.dart` per-chunk flush:** Left untouched to keep scope minimal and avoid touching the unused fallback path.

## 6. Concurrency & Checkpoint Safety

- `setPosition` + `writeFrom` remain strictly serialized inside `_writeQueue` (zero file-pointer races).
- `close()` drains `_writeQueue` and flushes before Tier 1/2/3 integrity verification and before `ChunkPersistenceManager().deleteCheckpoint()`.
- Writing after `close()` fails immediately with `StateError` without corrupting existing bytes.

## 7. Validation Results

- `dart format`: clean on `lib/file/chunk_manager.dart` and `test/chunk_writer_session_optimization_test.dart`.
- Focused tests (`test/chunk_writer_session_optimization_test.dart`, `test/p2p_transfer_engine_integration_test.dart`): **9 / 9 passed**.
- Full Flutter test suite (`flutter test --no-pub --reporter compact`, 53 files): **370 / 371 passed**; 1 CPU-load timing flake in `test/manifest_performance_and_resilience_test.dart` (`64ms` vs `<50ms` limit) passed **9 / 9** immediately on isolated re-run.
- `flutter analyze --no-pub`: **0 errors**, **1 existing warning** (`unused_import` in `test/batch_transfer_http404_and_lifecycle_test.dart:13`), **69 infos** (70 issues total).
- `flutter build apk --debug --no-pub`: **Succeeded** (`4.2s`).
- `flutter build windows --debug --no-pub`: **Succeeded** (`13.4s`).
- `pubspec.lock`: **unchanged**.
