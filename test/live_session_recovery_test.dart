import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/chunk_persistence_manager.dart';
import 'package:fluxshare/models/chunk.dart';
import 'package:fluxshare/models/manifest.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/models/transfer.dart';
import 'package:fluxshare/models/transfer_failure_reason.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/peer/peer_manager.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/transfer/host_recovery_coordinator.dart';
import 'package:fluxshare/transfer/manifest_replication_service.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';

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
    fileName: 'live_recovery.bin',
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

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fluxshare_live_rec_');
    ChunkPersistenceManager().setCustomDirectory(tempDir);
    PeerManager().clear();
  });

  tearDown(() async {
    PeerManager().clear();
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

  group('TransferEngine automatic live-session host recovery', () {
    test('transient failures below threshold do NOT trigger failover',
        () async {
      final bytes = Uint8List.fromList(List.generate(4096, (i) => i % 251));
      final manifest = _buildManifest('f_transient', bytes, 2048);
      final host = PeerInfo(
        peerId: 'host_h',
        deviceName: 'Host H',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: 1,
        webSocketPort: 1,
        availableChunks: {0, 1},
      );
      final engine = TransferEngine(
        manifest: manifest,
        destinationFile: File('${tempDir.path}/t.bin'),
        swarmPeers: [host],
        localServer: LocalServer(),
        localPeerId: 'peer_b',
        coordinatorPeerId: 'host_h',
        recoveryCoordinator: HostRecoveryCoordinator(
          originalCoordinatorPeerId: 'host_h',
          hostLossThreshold: 3,
        ),
      );

      // Two transient timeouts are below threshold 3.
      engine.handleChunkFailureForTest(
        0,
        'host_h',
        'timeout 1',
        failureReason: TransferFailureReason.timeoutHeaders,
      );
      engine.handleChunkFailureForTest(
        0,
        'host_h',
        'timeout 2',
        failureReason: TransferFailureReason.timeoutBody,
      );

      expect(engine.isHostLost, isFalse);
      expect(engine.activeCoordinatorPeerId, 'host_h');
      expect(engine.recoveryAttempts, 0);
      expect(host.connectionStatus, isNot('disconnected'));
      await engine.dispose();
    });

    test(
        'real 3-node session (HOST -> A -> B): HOST dies mid-transfer and B AUTOMATICALLY recovers missing chunks from A',
        () async {
      final payload = Uint8List.fromList(List.generate(8192, (i) => i % 251));
      final manifest = _buildManifest('file_live_auto_1', payload, 2048);

      // Receiver A runs the real LocalServer with replicated manifest & all chunks
      // (simulating chunks already downloaded & verified by A).
      final receiverAFile = File('${tempDir.path}/receiver_a.bin');
      await receiverAFile.writeAsBytes(payload, flush: true);
      final receiverAServer = LocalServer();
      receiverAServer.clearReceivers(notify: false);
      receiverAServer.localPeerId = 'peer_a';
      final repl = ManifestReplicationService();
      expect(
        repl.replicateToLocalServer(
          server: receiverAServer,
          manifest: manifest,
          localFile: receiverAFile,
          batchId: 'batch_live_a',
        ),
        isTrue,
      );
      for (int cid = 0; cid < manifest.chunkCount; cid++) {
        receiverAServer.markChunkAvailable(cid, fileId: manifest.fileId);
      }
      final peerAPort = await receiverAServer.start(preferredPort: 0);

      // Simulated HOST H that immediately drops (closed port -> connectionRefused).
      final deadHostSocket =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadHostPort = deadHostSocket.port;
      await deadHostSocket.close(force: true);

      final hostPeer = PeerInfo(
        peerId: 'host_h',
        deviceName: 'Host H',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: deadHostPort,
        webSocketPort: deadHostPort,
        availableChunks: {0, 1, 2, 3},
      );
      // Note: peerA intentionally starts with EMPTY availableChunks so B MUST
      // discover A's chunks automatically via syncPeerChunkAvailability()!
      final peerA = PeerInfo(
        peerId: 'peer_a',
        deviceName: 'Receiver A',
        platform: 'android',
        ip: '127.0.0.1',
        httpPort: peerAPort,
        webSocketPort: peerAPort,
        availableChunks: <int>{},
      );

      final destB = File('${tempDir.path}/receiver_b.bin');
      final engineB = TransferEngine(
        manifest: manifest,
        destinationFile: destB,
        swarmPeers: [hostPeer, peerA],
        localServer: receiverAServer,
        localPeerId: 'peer_b',
        coordinatorPeerId: 'host_h',
        concurrentWorkers: 2,
        scheduler: RoundRobinScheduler(),
        notifyCompletionOnFinish: false,
        recoveryCoordinator: HostRecoveryCoordinator(
          originalCoordinatorPeerId: 'host_h',
          hostLossThreshold: 2,
        ),
      );

      try {
        // Do NOT manually invoke recovery services — TransferEngine must detect
        // dead HOST, sync A's chunks via GET /peer, validate manifest from A,
        // elect A, download all 4 chunks through TransferEngine workers, and
        // pass 3-tier SHA-256 verification.
        final ok = await engineB.start().timeout(const Duration(seconds: 10));
        expect(ok, isTrue);
        expect(engineB.status, TransferStatus.completed);
        expect(engineB.isHostLost, isTrue);
        expect(engineB.activeCoordinatorPeerId, 'peer_a');
        expect(engineB.recoveryAttempts, greaterThanOrEqualTo(1));
        expect(hostPeer.connectionStatus, 'disconnected');
        expect(engineB.peerChunkContributions['peer_a'], 4);
        expect(
          sha256.convert(await destB.readAsBytes()).toString(),
          manifest.fileSha256,
        );
      } finally {
        await engineB.dispose();
        await receiverAServer.stop();
      }
    });

    test(
        'reports fatal failure instead of hanging or completing when NO surviving peer holds missing chunks',
        () async {
      final payload = Uint8List.fromList(List.generate(4096, (i) => i % 251));
      final manifest = _buildManifest('file_unrec_1', payload, 2048);

      final deadHostSocket =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadHostPort = deadHostSocket.port;
      await deadHostSocket.close(force: true);

      final hostPeer = PeerInfo(
        peerId: 'host_h',
        deviceName: 'Dead Host',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: deadHostPort,
        webSocketPort: deadHostPort,
        availableChunks: {0, 1},
      );

      final destFile = File('${tempDir.path}/unrec.bin');
      final engine = TransferEngine(
        manifest: manifest,
        destinationFile: destFile,
        swarmPeers: [hostPeer],
        localServer: LocalServer(),
        localPeerId: 'peer_b',
        coordinatorPeerId: 'host_h',
        concurrentWorkers: 1,
        scheduler: RoundRobinScheduler(),
        notifyCompletionOnFinish: false,
        recoveryCoordinator: HostRecoveryCoordinator(
          originalCoordinatorPeerId: 'host_h',
          hostLossThreshold: 2,
        ),
      );

      try {
        final ok = await engine.start().timeout(const Duration(seconds: 10));
        expect(ok, isFalse);
        expect(engine.status, TransferStatus.failed);
        expect(engine.isHostLost, isTrue);
        expect(engine.lastErrorMessage, contains('unavailable'));
      } finally {
        await engine.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    });
  });
}
