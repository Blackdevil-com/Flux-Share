import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/chunk_manager.dart';
import 'package:fluxshare/file/chunk_persistence_manager.dart';

void main() {
  group('ChunkWriterSession optimization & safety tests', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fluxshare_chunk_opt_');
      ChunkPersistenceManager().setCustomDirectory(tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('Periodic flushing reduces fsync barriers and final close flushes',
        () async {
      final file = File('${tempDir.path}/periodic.bin');
      const chunkSize = 1024;
      const chunkCount = 20;
      final session = ChunkWriterSession(
        file: file,
        totalSize: chunkSize * chunkCount,
        flushEveryNChunks: 8,
      );

      await session.open();
      expect(session.totalFlushes, 1); // initial open/truncate flush

      for (int i = 0; i < chunkCount; i++) {
        final data = Uint8List.fromList(List.filled(chunkSize, i));
        await session.writeVerifiedChunk(i * chunkSize, [data]);
      }

      // 20 writes with flushEveryNChunks=8 => flushes at #8 and #16 (+ open = 3)
      expect(session.totalWrites, chunkCount);
      expect(session.totalFlushes, 3);
      expect(session.writesSinceFlush, 4);

      // Final close flushes remaining 4 dirty chunks
      await session.close();
      expect(session.totalFlushes, 4);
      expect(session.writesSinceFlush, 0);
      expect(await file.length(), chunkSize * chunkCount);
    });

    test('flushEveryNChunks=1 preserves strict per-chunk flushing', () async {
      final file = File('${tempDir.path}/strict.bin');
      final session = ChunkWriterSession(
        file: file,
        totalSize: 4096,
        flushEveryNChunks: 1,
      );
      await session.open();
      for (int i = 0; i < 4; i++) {
        await session.writeChunk(i * 1024, List.filled(1024, i + 1));
      }
      expect(session.totalFlushes, 5); // 1 open + 4 per-chunk
      await session.close();
      expect(session.totalFlushes, 6); // +1 final close
    });

    test(
        'Concurrent out-of-order writes preserve exact offsets and SHA-256 hash',
        () async {
      final file = File('${tempDir.path}/concurrent.bin');
      const chunkSize = 4096;
      const chunkCount = 16;
      const totalSize = chunkSize * chunkCount;

      final expected = Uint8List(totalSize);
      for (int i = 0; i < chunkCount; i++) {
        final start = i * chunkSize;
        for (int j = 0; j < chunkSize; j++) {
          expected[start + j] = (i * 31 + j * 7) & 0xFF;
        }
      }
      final expectedHash = sha256.convert(expected).toString();

      final session = ChunkWriterSession(
        file: file,
        totalSize: totalSize,
        flushEveryNChunks: 4,
      );
      await session.open();

      // Dispatch writes in reverse/interleaved order concurrently.
      final futures = <Future<void>>[];
      for (int i = chunkCount - 1; i >= 0; i--) {
        final slice = expected.sublist(i * chunkSize, (i + 1) * chunkSize);
        final part1 = slice.sublist(0, 1500);
        final part2 = slice.sublist(1500);
        futures.add(session.writeVerifiedChunk(i * chunkSize, [part1, part2]));
      }
      await Future.wait(futures);

      // Verify OS page cache visibility before close (cooperative forwarding read).
      final midTransferChunk =
          await ChunkManager.readChunk(file, 5 * chunkSize, chunkSize);
      expect(
        midTransferChunk,
        expected.sublist(5 * chunkSize, 6 * chunkSize),
      );

      await session.close();

      final actualBytes = await file.readAsBytes();
      expect(actualBytes.length, totalSize);
      expect(sha256.convert(actualBytes).toString(), expectedHash);
    });

    test('Duplicate chunk overwrite keeps final bytes consistent', () async {
      final file = File('${tempDir.path}/duplicate.bin');
      final session = ChunkWriterSession(file: file, totalSize: 2048);
      await session.open();

      final first = List.filled(1024, 0xAA);
      final duplicate = List.filled(1024, 0xBB);
      await session.writeChunk(0, first);
      await session.writeChunk(0, duplicate);
      await session.writeChunk(1024, List.filled(1024, 0xCC));
      await session.close();

      final bytes = await file.readAsBytes();
      expect(bytes.sublist(0, 1024), duplicate);
      expect(bytes.sublist(1024, 2048), List.filled(1024, 0xCC));
    });

    test('Explicit flush clears dirty counter safely', () async {
      final file = File('${tempDir.path}/explicit_flush.bin');
      final session = ChunkWriterSession(
        file: file,
        totalSize: 3072,
        flushEveryNChunks: 16,
      );
      await session.open();
      await session.writeChunk(0, List.filled(1024, 0x11));
      expect(session.writesSinceFlush, 1);

      await session.flush();
      expect(session.writesSinceFlush, 0);
      expect(session.totalFlushes, 2); // open + explicit flush

      // Second flush when clean is a no-op
      await session.flush();
      expect(session.totalFlushes, 2);
      await session.close();
    });

    test('Writing after close throws StateError without corrupting file',
        () async {
      final file = File('${tempDir.path}/closed.bin');
      final session = ChunkWriterSession(file: file, totalSize: 1024);
      await session.open();
      await session.writeChunk(0, List.filled(1024, 0x42));
      await session.close();

      expect(
        () => session.writeChunk(0, List.filled(1024, 0x99)),
        throwsA(isA<StateError>()),
      );
      expect(await file.readAsBytes(), List.filled(1024, 0x42));
    });

    test('Checkpoint persistence survives partial flush and resumes accurately',
        () async {
      final file = File('${tempDir.path}/resume.bin');
      const fileId = 'resume_opt_test';
      const hash = 'abc123def456';
      final session = ChunkWriterSession(
        file: file,
        totalSize: 2048,
        flushEveryNChunks: 8,
      );
      await session.open();
      await session.writeChunk(0, List.filled(1024, 0x01));
      await session.flush();
      await ChunkPersistenceManager().saveCheckpoint(
        fileId: fileId,
        fileName: 'resume.bin',
        fileSha256: hash,
        fileSize: 2048,
        totalChunks: 2,
        verifiedChunks: {0},
      );
      await session.close();

      final restored = await ChunkPersistenceManager().loadCheckpoint(
        fileId: fileId,
        fileSha256: hash,
      );
      expect(restored, equals({0}));
    });
  });
}
