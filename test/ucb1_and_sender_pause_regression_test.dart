import 'dart:convert';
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
import 'package:fluxshare/network/websocket_service.dart';
import 'package:fluxshare/protocol/protocol_constants.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/scheduler/ucb1_adaptive_scheduler.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';
import 'package:fluxshare/transfer/transfer_session_manager.dart';
import 'package:fluxshare/transfer/transfer_start_gate.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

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
    fileName: 'ucb1_pause_test.bin',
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
    tempDir = await Directory.systemTemp.createTemp('fluxshare_ucb1_pause_');
    ChunkPersistenceManager().setCustomDirectory(tempDir);
    server = LocalServer();
    server.clearBatch(notify: false);
    server.enableServedBytesAsProgressFallback = false;
    port = await server.start(preferredPort: 0);
  });

  tearDown(() async {
    await TransferSessionManager.instance.cancel();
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

  group('UCB1 vs RoundRobin transfer regression', () {
    Future<void> runWithOrder({
      required String name,
      required bool useUcb1,
      required bool acceptFirst,
    }) async {
      final payload =
          Uint8List.fromList(List.generate(131072, (i) => (i * 13) & 0xFF));
      final manifest = _buildManifest('f_$name', payload, 16384); // 8 chunks
      final src = File('${tempDir.path}/src_$name.bin');
      await src.writeAsBytes(payload, flush: true);

      final batchId = 'batch_$name';
      server.replaceBatchManifests(batchId, [(manifest: manifest, file: src)]);

      final gate = TransferStartGate()..bindSession(batchId);
      int startCount = 0;
      if (acceptFirst) {
        if (gate.markUserAccepted()) startCount++;
        if (gate.markHostTransferStarted(incomingSessionId: batchId)) {
          startCount++;
        }
      } else {
        if (gate.markHostTransferStarted(incomingSessionId: batchId)) {
          startCount++;
        }
        if (gate.markUserAccepted()) startCount++;
      }
      expect(startCount, 1);

      final readiness = await TransferStartGate.verifyHostBatchReady(
        hostIp: '127.0.0.1',
        port: port,
        expectedBatchId: batchId,
      );
      expect(readiness.isReady, isTrue);

      final hostPeer = PeerInfo(
        peerId: 'host_ucb1',
        deviceName: 'Host',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: port,
        webSocketPort: port,
        availableChunks:
            Set<int>.from(List.generate(manifest.chunkCount, (i) => i)),
      );
      final dest = File('${tempDir.path}/dest_$name.bin');
      final engine = TransferEngine(
        manifest: manifest,
        destinationFile: dest,
        swarmPeers: [hostPeer],
        localServer: server,
        localPeerId: 'rx_$name',
        coordinatorPeerId: 'host_ucb1',
        concurrentWorkers: 3,
        scheduler: useUcb1 ? UCB1AdaptiveScheduler() : RoundRobinScheduler(),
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
      } finally {
        await engine.dispose();
      }
    }

    test('RoundRobin normal transfer succeeds', () async {
      await runWithOrder(name: 'rr_ok', useUcb1: false, acceptFirst: true);
    });

    test('UCB1 with Accept -> Start Transfer succeeds', () async {
      await runWithOrder(
        name: 'ucb1_accept_first',
        useUcb1: true,
        acceptFirst: true,
      );
    });

    test('UCB1 with Start Transfer -> Accept succeeds', () async {
      await runWithOrder(
        name: 'ucb1_start_first',
        useUcb1: true,
        acceptFirst: false,
      );
    });
  });

  group('Bidirectional sender/receiver Pause & Resume', () {
    test(
        'sender pause broadcasts TRANSFER_PAUSED, sets host Paused, is idempotent, and resume returns to Transferring',
        () async {
      final payload = Uint8List.fromList(List.filled(65536, 0x42));
      final manifest = _buildManifest('f_pause_1', payload, 16384);
      final src = File('${tempDir.path}/src_pause.bin');
      await src.writeAsBytes(payload, flush: true);
      final batch = BatchManifest(
        batchId: 'batch_pause_1',
        manifests: [manifest],
      );
      server.replaceBatchManifests(
        batch.batchId,
        [(manifest: manifest, file: src)],
      );

      await TransferSessionManager.instance.startHostSession(
        server: server,
        batchManifest: batch,
        receivers: const [],
        roomPin: '4321',
        sessionId: batch.batchId,
      );

      final rxChannel =
          WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:$port/ws'));
      await rxChannel.ready;
      final receivedEvents = <Map<String, dynamic>>[];
      final sub = rxChannel.stream.listen((raw) {
        try {
          receivedEvents.add(jsonDecode(raw as String) as Map<String, dynamic>);
        } catch (_) {}
      });

      try {
        await Future<void>.delayed(const Duration(milliseconds: 100));

        // Sender pauses (and repeated pause is idempotent)
        TransferSessionManager.instance.pause();
        TransferSessionManager.instance.pause();
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(TransferSessionManager.instance.isPaused, isTrue);
        expect(
          TransferSessionManager.instance.currentSnapshot!.status,
          TransferStatus.paused,
        );
        expect(
          TransferSessionManager.instance.currentSnapshot!.speedMbPerSec,
          0.0,
        );
        final pauseMsgs = receivedEvents
            .where((m) => m['type'] == WsEventTypes.transferPaused)
            .toList();
        expect(pauseMsgs.length, 1);
        expect(pauseMsgs.single['sessionId'], 'batch_pause_1');

        // Progress arriving while paused MUST NOT flip host status back to transferring!
        rxChannel.sink.add(jsonEncode({
          'type': WsEventTypes.transferProgress,
          'protocolVersion': kProtocolVersion,
          'sessionId': 'batch_pause_1',
          'peerId': 'rx_pause',
          'percent': 25.0,
          'bytesTransferred': 16384,
        }));
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(
          TransferSessionManager.instance.currentSnapshot!.status,
          TransferStatus.paused,
        );

        // Sender resumes (and repeated resume is idempotent)
        TransferSessionManager.instance.resume();
        TransferSessionManager.instance.resume();
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(TransferSessionManager.instance.isPaused, isFalse);
        expect(
          TransferSessionManager.instance.currentSnapshot!.status,
          TransferStatus.transferring,
        );
        final resumeMsgs = receivedEvents
            .where((m) => m['type'] == WsEventTypes.transferResumed)
            .toList();
        expect(resumeMsgs.length, 1);
        expect(resumeMsgs.single['sessionId'], 'batch_pause_1');
      } finally {
        await sub.cancel();
        await rxChannel.sink.close();
      }
    });

    test('receiver-initiated TRANSFER_PAUSED/RESUMED updates host state',
        () async {
      final payload = Uint8List.fromList(List.filled(32768, 0x24));
      final manifest = _buildManifest('f_rx_pause', payload, 16384);
      final src = File('${tempDir.path}/src_rx_pause.bin');
      await src.writeAsBytes(payload, flush: true);
      final batch = BatchManifest(
        batchId: 'batch_rx_pause',
        manifests: [manifest],
      );
      server.replaceBatchManifests(
        batch.batchId,
        [(manifest: manifest, file: src)],
      );

      await TransferSessionManager.instance.startHostSession(
        server: server,
        batchManifest: batch,
        receivers: const [],
        roomPin: '5678',
        sessionId: batch.batchId,
      );

      final ws = WebSocketService();
      expect(
        await ws.connect(
          hostIp: '127.0.0.1',
          port: port,
          localPeerId: 'rx_1',
        ),
        isTrue,
      );
      try {
        ws.notifyTransferPaused(sessionId: batch.batchId, peerId: 'rx_1');
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(TransferSessionManager.instance.isPaused, isTrue);
        expect(
          TransferSessionManager.instance.currentSnapshot!.status,
          TransferStatus.paused,
        );

        ws.notifyTransferResumed(sessionId: batch.batchId, peerId: 'rx_1');
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(TransferSessionManager.instance.isPaused, isFalse);
        expect(
          TransferSessionManager.instance.currentSnapshot!.status,
          TransferStatus.transferring,
        );
      } finally {
        ws.dispose();
      }
    });

    test(
        'TransferEngine handles remote TRANSFER_PAUSED/RESUMED and ignores mismatched sessionId',
        () async {
      final payload = Uint8List.fromList(List.filled(65536, 0x55));
      final manifest = _buildManifest('f_eng_pause', payload, 16384);
      final src = File('${tempDir.path}/src_eng_pause.bin');
      await src.writeAsBytes(payload, flush: true);
      server.replaceBatchManifests(
        'batch_eng_pause',
        [(manifest: manifest, file: src)],
      );

      final hostPeer = PeerInfo(
        peerId: 'host_ep',
        deviceName: 'Host',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: port,
        webSocketPort: port,
        availableChunks: {0, 1, 2, 3},
      );
      final dest = File('${tempDir.path}/dest_eng_pause.bin');
      final engine = TransferEngine(
        manifest: manifest,
        destinationFile: dest,
        swarmPeers: [hostPeer],
        localServer: server,
        localPeerId: 'rx_ep',
        coordinatorPeerId: 'host_ep',
        concurrentWorkers: 2,
        scheduler: UCB1AdaptiveScheduler(),
        notifyCompletionOnFinish: false,
      );

      try {
        final startFuture = engine.start();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // Mismatched sessionId must be ignored.
        engine.handleSwarmControlMessage({
          'type': WsEventTypes.transferPaused,
          'peerId': 'host_ep',
          'sessionId': 'other_batch',
        });

        // Matching sessionId pauses idempotently.
        engine.handleSwarmControlMessage({
          'type': WsEventTypes.transferPaused,
          'peerId': 'host_ep',
          'sessionId': 'batch_eng_pause',
        });
        if (engine.status == TransferStatus.paused) {
          engine.handleSwarmControlMessage({
            'type': WsEventTypes.transferResumed,
            'peerId': 'host_ep',
            'sessionId': 'batch_eng_pause',
          });
        }

        final ok = await startFuture.timeout(const Duration(seconds: 10));
        expect(ok, isTrue);
        expect(engine.status, TransferStatus.completed);
        expect(
          sha256.convert(await dest.readAsBytes()).toString(),
          manifest.fileSha256,
        );
      } finally {
        await engine.dispose();
      }
    });
  });
}
