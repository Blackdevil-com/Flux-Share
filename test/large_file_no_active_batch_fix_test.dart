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
import 'package:fluxshare/protocol/protocol_constants.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';
import 'package:fluxshare/transfer/transfer_session_manager.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

Manifest _buildSyntheticManifest(String fileId, int fileSize, int chunkSize) {
  final chunks = <ChunkMeta>[];
  int offset = 0;
  int id = 0;
  while (offset < fileSize) {
    final len =
        (offset + chunkSize <= fileSize) ? chunkSize : fileSize - offset;
    chunks.add(ChunkMeta(
      chunkId: id,
      offset: offset,
      length: len,
      sha256: 'deadbeef',
    ));
    offset += len;
    id++;
  }
  return Manifest(
    fileId: fileId,
    fileName: 'synthetic_$fileSize.mp4',
    fileSize: fileSize,
    fileSha256: 'cafebabe',
    chunkSize: chunkSize,
    chunkCount: chunks.length,
    mimeType: 'video/mp4',
    chunks: chunks,
  );
}

Manifest _buildRealManifest(String fileId, Uint8List bytes, int chunkSize) {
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
    fileName: 'real_transfer.bin',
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
    tempDir = await Directory.systemTemp.createTemp('fluxshare_404_fix_');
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

  group('Large-file manifest arithmetic (no 150 MB threshold or overflow)', () {
    test(
        'sizes 10MB, 100MB, 150MB, 151MB, 300MB, and 808.4MB compute exact chunks',
        () {
      const mb = 1024 * 1024;
      for (final size in [
        10 * mb,
        100 * mb,
        150 * mb,
        151 * mb,
        300 * mb,
        (808.4 * mb).round(),
      ]) {
        const chunkSize = 4 * mb;
        final m = _buildSyntheticManifest('sz_$size', size, chunkSize);
        expect(m.fileSize, size);
        expect(m.chunkCount, (size / chunkSize).ceil());
        final sum = m.chunks.fold<int>(0, (acc, c) => acc + c.length);
        expect(sum, size);
        expect(m.chunks.last.offset + m.chunks.last.length, size);
      }
    });
  });

  group('Stale receiver 100% completion & premature clearBatch regression', () {
    test(
        'startHostSession resets stale 100% receiver to 0% / 0 bytes and keeps activeBatchId alive',
        () async {
      final ws = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:$port/ws'));
      await ws.ready;

      try {
        // Simulate Transfer 1 completing: receiver is in ConnectedReceivers at 100%.
        ws.sink.add(jsonEncode({
          'type': WsEventTypes.receiverJoined,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_android_ken',
          'deviceName': 'Ken',
          'platform': 'android',
        }));
        ws.sink.add(jsonEncode({
          'type': WsEventTypes.transferCompleted,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_android_ken',
        }));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(server.connectedReceivers.single.progressPercent, 100.0);

        // Now start Transfer 2: 808.4 MB video!
        final largeSize = (808.4 * 1024 * 1024).round();
        final largeManifest = _buildSyntheticManifest(
            'ms_dhoni_808mb', largeSize, 4 * 1024 * 1024);
        final dummyFile = File('${tempDir.path}/dummy.bin');
        await dummyFile.writeAsBytes([1, 2, 3], flush: true);
        server.replaceBatchManifests(
          'batch_808mb',
          [(manifest: largeManifest, file: dummyFile)],
        );

        final batch = BatchManifest(
          batchId: 'batch_808mb',
          manifests: [largeManifest],
        );

        await TransferSessionManager.instance.startHostSession(
          server: server,
          batchManifest: batch,
          receivers: const [],
          roomPin: '1234',
          sessionId: 'batch_808mb',
        );

        // MUST start at 0% / 0 bytes, NOT inherit stale 100%!
        final snap = TransferSessionManager.instance.currentSnapshot!;
        expect(snap.status, TransferStatus.transferring);
        expect(snap.progressPercent, 0.0);
        expect(snap.bytesTransferred, 0);
        expect(snap.receiverProgressMap['peer_android_ken'], 0.0);
        expect(server.hasActiveBatch, isTrue);
        expect(server.activeBatchId, 'batch_808mb');

        // A bogus TRANSFER_PROGRESS reporting 100% with 0 bytes MUST NOT complete!
        ws.sink.add(jsonEncode({
          'type': WsEventTypes.transferProgress,
          'protocolVersion': kProtocolVersion,
          'sessionId': 'batch_808mb',
          'peerId': 'peer_android_ken',
          'percent': 100.0,
          'bytesTransferred': 0,
        }));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(
          TransferSessionManager.instance.currentSnapshot!.status,
          TransferStatus.transferring,
        );
        expect(server.hasActiveBatch, isTrue);

        // Only real TRANSFER_COMPLETED (setting bytes == totalBytes) completes!
        ws.sink.add(jsonEncode({
          'type': WsEventTypes.transferCompleted,
          'protocolVersion': kProtocolVersion,
          'sessionId': 'batch_808mb',
          'peerId': 'peer_android_ken',
          'fileId': 'ms_dhoni_808mb',
        }));
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(
          TransferSessionManager.instance.currentSnapshot!.status,
          TransferStatus.completed,
        );
      } finally {
        await ws.sink.close();
      }
    });

    test(
        'real LocalServer + TransferEngine keeps batch active until SHA-256 passes',
        () async {
      final payload = Uint8List.fromList(List.generate(65536, (i) => i % 251));
      final manifest = _buildRealManifest('live_batch_ok', payload, 16384);
      final src = File('${tempDir.path}/src.bin');
      await src.writeAsBytes(payload, flush: true);

      server.replaceBatchManifests(
        'batch_live_ok',
        [(manifest: manifest, file: src)],
      );

      final hostPeer = PeerInfo(
        peerId: 'host_1',
        deviceName: 'Host',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: port,
        webSocketPort: port,
        availableChunks: {0, 1, 2, 3},
      );
      final dest = File('${tempDir.path}/dest.bin');
      final engine = TransferEngine(
        manifest: manifest,
        destinationFile: dest,
        swarmPeers: [hostPeer],
        localServer: server,
        localPeerId: 'rx_1',
        coordinatorPeerId: 'host_1',
        concurrentWorkers: 2,
        scheduler: RoundRobinScheduler(),
        notifyCompletionOnFinish: false,
      );

      try {
        expect(server.hasActiveBatch, isTrue);
        final ok = await engine.start().timeout(const Duration(seconds: 10));
        expect(ok, isTrue);
        expect(engine.status, TransferStatus.completed);
        expect(server.hasActiveBatch, isTrue);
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
