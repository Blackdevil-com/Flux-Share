import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/chunk_persistence_manager.dart';
import 'package:fluxshare/models/batch_manifest.dart';
import 'package:fluxshare/models/chunk.dart';
import 'package:fluxshare/models/manifest.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/models/transfer.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';
import 'package:fluxshare/transfer/transfer_start_gate.dart';

Manifest _buildManifest(String fileId, Uint8List bytes, int chunkSize) {
  final chunks = <ChunkMeta>[];
  int offset = 0;
  int id = 0;
  while (offset < bytes.length) {
    final len = (offset + chunkSize <= bytes.length)
        ? chunkSize
        : bytes.length - offset;
    final slice = bytes.sublist(offset, offset + len);
    chunks.add(ChunkMeta(
      chunkId: id,
      offset: offset,
      length: len,
      sha256: sha256.convert(slice).toString(),
    ));
    offset += len;
    id++;
  }
  return Manifest(
    fileId: fileId,
    fileName: 'order_test.bin',
    fileSize: bytes.length,
    fileSha256: sha256.convert(bytes).toString(),
    chunkSize: chunkSize,
    chunkCount: chunks.length,
    mimeType: 'application/octet-stream',
    chunks: chunks,
  );
}

void main() {
  late Directory tempDir;
  late LocalServer server;
  late int port;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fluxshare_order_gate_');
    ChunkPersistenceManager().setCustomDirectory(tempDir);
    server = LocalServer();
    server.clearBatch(notify: false);
    port = await server.start(preferredPort: 0);
  });

  tearDown(() async {
    server.clearBatch(notify: false);
    await server.stop();
    if (await tempDir.exists()) {
      for (int attempt = 0; attempt < 3; attempt++) {
        try {
          await tempDir.delete(recursive: true);
          break;
        } on PathAccessException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }
  });

  Future<bool> runSequence({
    required String batchId,
    required bool acceptFirst,
  }) async {
    final payload = Uint8List.fromList(List.generate(65536, (i) => i % 251));
    final manifest = _buildManifest('f_$batchId', payload, 16384);
    final src = File('${tempDir.path}/src_$batchId.bin');
    await src.writeAsBytes(payload, flush: true);

    server.replaceBatchManifests(
      batchId,
      [(manifest: manifest, file: src)],
    );

    final gate = TransferStartGate()..bindSession(batchId);
    int startCalls = 0;

    if (acceptFirst) {
      // Sequence A: Accept -> Start Transfer
      if (gate.markUserAccepted()) startCalls++;
      expect(startCalls, 0); // must NOT start yet
      if (gate.markHostTransferStarted(incomingSessionId: batchId)) {
        startCalls++;
      }
    } else {
      // Sequence B: Start Transfer -> Accept
      if (gate.markHostTransferStarted(incomingSessionId: batchId)) {
        startCalls++;
      }
      expect(startCalls, 0); // must NOT start yet
      if (gate.markUserAccepted()) startCalls++;
    }

    // Rapid repeated taps / duplicate events MUST remain idempotent.
    expect(gate.markUserAccepted(), isFalse);
    expect(gate.markHostTransferStarted(incomingSessionId: batchId), isFalse);
    expect(startCalls, 1);

    final readiness = await TransferStartGate.verifyHostBatchReady(
      hostIp: '127.0.0.1',
      port: port,
      expectedBatchId: batchId,
    );
    expect(readiness.isReady, isTrue);

    final batch = BatchManifest(batchId: batchId, manifests: [manifest]);
    final hostPeer = PeerInfo(
      peerId: 'host_order',
      deviceName: 'Host',
      platform: 'windows',
      ip: '127.0.0.1',
      httpPort: port,
      webSocketPort: port,
      availableChunks: {0, 1, 2, 3},
    );
    final dest = File('${tempDir.path}/dest_$batchId.bin');
    final engine = TransferEngine(
      manifest: batch.manifests.first,
      destinationFile: dest,
      swarmPeers: [hostPeer],
      localServer: server,
      localPeerId: 'rx_order',
      coordinatorPeerId: 'host_order',
      concurrentWorkers: 2,
      scheduler: RoundRobinScheduler(),
      notifyCompletionOnFinish: false,
    );
    try {
      final ok = await engine.start().timeout(const Duration(seconds: 10));
      expect(ok, isTrue);
      expect(engine.status, TransferStatus.completed);
      expect(
        sha256.convert(await dest.readAsBytes()).toString(),
        manifest.fileSha256,
      );
      return ok;
    } finally {
      await engine.dispose();
    }
  }

  group('Order-independent Transfer Acceptance & Start Gate', () {
    test('Test A: Accept -> Start Transfer succeeds with SHA-256 verification',
        () async {
      expect(
        await runSequence(batchId: 'batch_seq_a', acceptFirst: true),
        isTrue,
      );
    });

    test('Test B: Start Transfer -> Accept succeeds with SHA-256 verification',
        () async {
      expect(
        await runSequence(batchId: 'batch_seq_b', acceptFirst: false),
        isTrue,
      );
    });

    test('Ignores stale TRANSFER_START from a different session ID', () {
      final gate = TransferStartGate()..bindSession('batch_new');
      expect(gate.markUserAccepted(), isFalse);
      expect(
        gate.markHostTransferStarted(incomingSessionId: 'batch_old'),
        isFalse,
      );
      expect(gate.startInitiated, isFalse);
      expect(
        gate.markHostTransferStarted(incomingSessionId: 'batch_new'),
        isTrue,
      );
    });

    test(
        'verifyHostBatchReady rejects missing batch (HTTP 404) without downloading',
        () async {
      // No active batch registered on LocalServer!
      final readiness = await TransferStartGate.verifyHostBatchReady(
        hostIp: '127.0.0.1',
        port: port,
        expectedBatchId: 'batch_missing',
      );
      expect(readiness.isReady, isFalse);
      expect(readiness.statusCode, 404);
      expect(readiness.message, contains('no active batch'));
    });

    test('verifyHostBatchReady rejects mismatched active batchId (HTTP 409)',
        () async {
      final payload = Uint8List.fromList(List.filled(64, 7));
      final manifest = _buildManifest('f_mismatch', payload, 64);
      final src = File('${tempDir.path}/src_mm.bin');
      await src.writeAsBytes(payload, flush: true);
      server.replaceBatchManifests(
        'batch_other',
        [(manifest: manifest, file: src)],
      );

      final readiness = await TransferStartGate.verifyHostBatchReady(
        hostIp: '127.0.0.1',
        port: port,
        expectedBatchId: 'batch_expected',
      );
      expect(readiness.isReady, isFalse);
      expect(readiness.statusCode, 409);
    });

    test(
        'releaseStartLockOnFailure allows safe retry after transient not-ready',
        () {
      final gate = TransferStartGate()..bindSession('batch_retry');
      expect(gate.markUserAccepted(), isFalse);
      expect(
        gate.markHostTransferStarted(incomingSessionId: 'batch_retry'),
        isTrue,
      );
      expect(gate.startInitiated, isTrue);

      gate.releaseStartLockOnFailure();
      expect(gate.startInitiated, isFalse);
      expect(gate.markUserAccepted(), isTrue);
    });
  });
}
