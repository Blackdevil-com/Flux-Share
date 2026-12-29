import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/file_hasher.dart';
import 'package:fluxshare/file/manifest_service.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/network/http_client.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/scheduler/chunk_scheduler.dart';
import 'package:fluxshare/scheduler/sequential_priority_scheduler.dart';
import 'package:fluxshare/scheduler/ucb1_adaptive_scheduler.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';
import 'package:fluxshare/transfer/transfer_session_manager.dart';

/// Creates a deterministic file of [sizeBytes] using bounded 4 MB buffers.
/// Uses a fast repeating pattern so 800-850 MB generation takes < 2 seconds on SSD.
Future<File> _generateDeterministicFile(Directory dir, String name, int sizeBytes) async {
  final file = File('${dir.path}/$name');
  final raf = await file.open(mode: FileMode.write);
  try {
    const blockSize = 4 * 1024 * 1024;
    final block = Uint8List(blockSize);
    for (int i = 0; i < blockSize; i++) {
      block[i] = (i * 31 + 17) & 0xFF;
    }
    int remaining = sizeBytes;
    while (remaining > 0) {
      final toWrite = remaining >= blockSize ? blockSize : remaining;
      if (toWrite == blockSize) {
        await raf.writeFrom(block);
      } else {
        await raf.writeFrom(block, 0, toWrite);
      }
      remaining -= toWrite;
    }
    await raf.flush();
  } finally {
    await raf.close();
  }
  return file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Disable verbose isolate progress printing during large-file matrix tests.
  ManifestService.disableIsolatesForTesting = true;

  late Directory tempDir;
  late LocalServer hostServer;
  late LocalServer receiverServer;
  HttpOverrides? prevOverrides;

  setUp(() async {
    prevOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    tempDir = await Directory.systemTemp.createTemp('fluxshare_800mb_diag_');
    hostServer = LocalServer();
    hostServer.clearBatch(notify: false);
    await hostServer.start(preferredPort: 0);
    receiverServer = LocalServer();
  });

  tearDown(() async {
    await TransferSessionManager.instance.cancel();
    hostServer.clearBatch(notify: false);
    await hostServer.stop();
    HttpOverrides.global = prevOverrides;
    if (await tempDir.exists()) {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'Large-file matrix: 100 MB, 150 MB, 200 MB, 300 MB, 500 MB, 800 MB, 850 MB (Sequential & UCB1 on 150/800 MB)',
    () async {
      final matrix = <({String label, int bytes, List<({String name, ChunkScheduler Function() build})> schedulers})>[
        (
          label: '100MB',
          bytes: 100 * 1024 * 1024,
          schedulers: [(name: 'sequential', build: () => SequentialPriorityScheduler())],
        ),
        (
          label: '150MB',
          bytes: 150 * 1024 * 1024 + 12345, // includes final partial chunk
          schedulers: [
            (name: 'sequential', build: () => SequentialPriorityScheduler()),
            (name: 'ucb1', build: () => UCB1AdaptiveScheduler()),
          ],
        ),
        (
          label: '200MB',
          bytes: 200 * 1024 * 1024,
          schedulers: [(name: 'sequential', build: () => SequentialPriorityScheduler())],
        ),
        (
          label: '300MB',
          bytes: 300 * 1024 * 1024,
          schedulers: [(name: 'sequential', build: () => SequentialPriorityScheduler())],
        ),
        (
          label: '500MB',
          bytes: 500 * 1024 * 1024,
          schedulers: [(name: 'sequential', build: () => SequentialPriorityScheduler())],
        ),
        (
          label: '800MB',
          bytes: 800 * 1024 * 1024 + 54321, // includes final partial chunk (>500MB -> 4 MB chunks)
          schedulers: [
            (name: 'sequential', build: () => SequentialPriorityScheduler()),
            (name: 'ucb1', build: () => UCB1AdaptiveScheduler()),
          ],
        ),
        (
          label: '850MB',
          bytes: 850 * 1024 * 1024 + 777,
          schedulers: [(name: 'ucb1', build: () => UCB1AdaptiveScheduler())],
        ),
      ];

      for (final item in matrix) {
        final srcFile = await _generateDeterministicFile(tempDir, 'src_${item.label}.bin', item.bytes);
        final manifest = await ManifestService.generateManifest(
          srcFile,
          fileId: 'file_${item.label}',
        );

        // Verify integer-safe chunk count & offset arithmetic including partial final chunk
        final expectedChunks = (item.bytes + manifest.chunkSize - 1) ~/ manifest.chunkSize;
        expect(manifest.chunkCount, expectedChunks, reason: '${item.label} chunkCount mismatch');
        int totalOffsetCovered = 0;
        for (int i = 0; i < manifest.chunks.length; i++) {
          final c = manifest.chunks[i];
          expect(c.chunkId, i);
          expect(c.offset, totalOffsetCovered);
          totalOffsetCovered += c.length;
        }
        expect(totalOffsetCovered, item.bytes);

        final manifestJsonBytes = utf8.encode(jsonEncode(manifest.toJson())).length;
        final batchId = 'batch_${item.label}';

        for (final sched in item.schedulers) {
          hostServer.replaceBatchManifests(
            batchId,
            [(manifest: manifest, file: srcFile)],
          );

          // Verify manifest retrieval via real P2PHttpClient
          final httpClient = P2PHttpClient();
          final fetchRes = await httpClient.downloadBatchManifest('127.0.0.1', hostServer.port);
          httpClient.close();
          expect(fetchRes, isA<BatchManifestFetchSuccess>(),
              reason: '${item.label}/${sched.name} manifest fetch failed');
          final fetched = (fetchRes as BatchManifestFetchSuccess).batchManifest;
          expect(fetched.batchId, batchId);
          expect(fetched.manifests.first.chunkCount, manifest.chunkCount);

          final destFile = File('${tempDir.path}/out_${item.label}_${sched.name}.bin');
          final hostPeer = PeerInfo(
            peerId: 'host_127.0.0.1',
            deviceName: 'Host',
            platform: 'windows',
            ip: '127.0.0.1',
            httpPort: hostServer.port,
            webSocketPort: hostServer.port,
            availableChunks: Set.from(List.generate(manifest.chunkCount, (i) => i)),
            availableChunksByFile: {
              manifest.fileId: Set.from(List.generate(manifest.chunkCount, (i) => i)),
            },
          );

          final sw = Stopwatch()..start();
          final engine = TransferEngine(
            manifest: manifest,
            destinationFile: destFile,
            swarmPeers: [hostPeer],
            localServer: receiverServer,
            localPeerId: 'rx_${item.label}_${sched.name}',
            coordinatorPeerId: hostPeer.peerId,
            concurrentWorkers: 4,
            scheduler: sched.build(),
            notifyCompletionOnFinish: false,
            allowLegacyFallback: true,
          );

          bool ok = false;
          try {
            ok = await engine.start();
            sw.stop();
            debugPrint(
              '[MATRIX] size=${item.label} bytes=${item.bytes} chunkSize=${manifest.chunkSize} '
              'chunks=${manifest.chunkCount} manifestBytes=$manifestJsonBytes batchId=$batchId '
              'fileId=${manifest.fileId} scheduler=${sched.name} workers=4 ok=$ok '
              'elapsedMs=${sw.elapsedMilliseconds} err=${engine.lastErrorMessage}',
            );
            expect(ok, isTrue,
                reason: '${item.label}/${sched.name} failed: ${engine.lastErrorMessage}');
            expect(hostServer.activeBatchId, batchId,
                reason: '${item.label}/${sched.name} batch cleared prematurely');
            expect(await destFile.length(), item.bytes);
            expect(await FileHasher.computeFileSha256(destFile), manifest.fileSha256);
          } finally {
            await engine.dispose();
            if (await destFile.exists()) {
              await destFile.delete();
            }
          }
        }

        if (await srcFile.exists()) {
          await srcFile.delete();
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
