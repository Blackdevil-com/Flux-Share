import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/chunk_persistence_manager.dart';
import 'package:fluxshare/models/chunk.dart';
import 'package:fluxshare/models/manifest.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/models/transfer.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/peer/peer_manager.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/transfer/host_recovery_coordinator.dart';
import 'package:fluxshare/transfer/manifest_replication_service.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';

Manifest _buildManifest(
  String fileId,
  Uint8List bytes,
  int chunkSize, {
  String fileName = 'recovery_sample.bin',
}) {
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
    fileName: fileName,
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
    tempDir = await Directory.systemTemp.createTemp('fluxshare_recovery_');
    ChunkPersistenceManager().setCustomDirectory(tempDir);
    PeerManager().clear();
  });

  tearDown(() async {
    PeerManager().clear();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('Manifest validation & compatibility', () {
    test('accepts valid manifest and rejects corrupted/incompatible manifests',
        () {
      final bytes = Uint8List.fromList(List.generate(64, (i) => i));
      final valid = _buildManifest('f_valid', bytes, 16);
      expect(
          ManifestReplicationService.validateManifest(valid).isValid, isTrue);

      final badCount = Manifest(
        fileId: 'f_valid',
        fileName: 'a.bin',
        fileSize: 64,
        fileSha256: valid.fileSha256,
        chunkSize: 16,
        chunkCount: 99,
        mimeType: 'application/octet-stream',
        chunks: valid.chunks,
      );
      expect(
        ManifestReplicationService.validateManifest(badCount).isValid,
        isFalse,
      );

      final badOffset = Manifest(
        fileId: 'f_valid',
        fileName: 'a.bin',
        fileSize: 64,
        fileSha256: valid.fileSha256,
        chunkSize: 16,
        chunkCount: valid.chunkCount,
        mimeType: 'application/octet-stream',
        chunks: [
          valid.chunks[0],
          ChunkMeta(
            chunkId: 1,
            offset: 999,
            length: valid.chunks[1].length,
            sha256: valid.chunks[1].sha256,
          ),
          valid.chunks[2],
          valid.chunks[3],
        ],
      );
      expect(
        ManifestReplicationService.validateManifest(badOffset).isValid,
        isFalse,
      );

      final tamperedBytes = Uint8List.fromList(List.generate(64, (i) => i + 1));
      final incompatible = _buildManifest('f_valid', tamperedBytes, 16);
      expect(
        ManifestReplicationService.areManifestsCompatible(valid, incompatible),
        isFalse,
      );
      expect(
        ManifestReplicationService.areManifestsCompatible(valid, valid),
        isTrue,
      );
    });
  });

  group('HostRecoveryCoordinator deterministic recovery', () {
    test('distinguishes transient errors from confirmed host loss', () {
      final coord = HostRecoveryCoordinator(
        originalCoordinatorPeerId: 'host_h',
        hostLossThreshold: 3,
      );
      expect(coord.recordHostFailure(), isFalse);
      expect(coord.recordHostFailure(), isFalse);
      coord.recordHostHealthy();
      expect(coord.consecutiveHostFailures, 0);
      expect(coord.isHostLost, isFalse);

      expect(coord.recordHostFailure(), isFalse);
      expect(coord.recordHostFailure(), isFalse);
      expect(coord.recordHostFailure(), isTrue);
      expect(coord.isHostLost, isTrue);
    });

    test('elects deterministic coordinator and detects unrecoverable chunks',
        () {
      final coord = HostRecoveryCoordinator(
        originalCoordinatorPeerId: 'host_h',
        maxRecoveryAttempts: 2,
      );
      final host = PeerInfo(
        peerId: 'host_h',
        deviceName: 'Host',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: 8080,
        webSocketPort: 8080,
        connectionStatus: 'disconnected',
        availableChunks: {0, 1, 2, 3},
      );
      final peerA = PeerInfo(
        peerId: 'peer_a',
        deviceName: 'Peer A',
        platform: 'android',
        ip: '127.0.0.1',
        httpPort: 8081,
        webSocketPort: 8081,
        availableChunksByFile: {
          'f1': {0, 1, 2}
        },
      );
      final peerB = PeerInfo(
        peerId: 'peer_b',
        deviceName: 'Peer B',
        platform: 'android',
        ip: '127.0.0.1',
        httpPort: 8082,
        webSocketPort: 8082,
        availableChunksByFile: {
          'f1': {2, 3}
        },
      );

      final recoverable = coord.assessRecoverability(
        fileId: 'f1',
        missingChunks: {0, 1, 2, 3},
        candidates: [host, peerA, peerB],
      );
      expect(recoverable.canRecover, isTrue);
      expect(recoverable.unrecoverableChunks, isEmpty);
      expect(recoverable.electedCoordinatorPeerId, 'peer_a');
      expect(coord.beginRecovery(recoverable), isTrue);
      expect(coord.activeCoordinatorPeerId, 'peer_a');

      // Now simulate missing chunk 3 unavailable from every surviving peer.
      peerB.connectionStatus = 'disconnected';
      final unrecoverable = coord.assessRecoverability(
        fileId: 'f1',
        missingChunks: {0, 1, 2, 3},
        candidates: [host, peerA, peerB],
      );
      expect(unrecoverable.canRecover, isFalse);
      expect(unrecoverable.unrecoverableChunks, equals({3}));
      expect(coord.beginRecovery(unrecoverable), isFalse);
    });

    test('caps recovery attempts and breaks ties lexicographically', () {
      final coord = HostRecoveryCoordinator(
        originalCoordinatorPeerId: 'host_h',
        maxRecoveryAttempts: 1,
      );
      final pZ = PeerInfo(
        peerId: 'peer_z',
        deviceName: 'Z',
        platform: 'linux',
        ip: '127.0.0.1',
        httpPort: 8081,
        webSocketPort: 8081,
        availableChunks: {0, 1},
      );
      final pA = PeerInfo(
        peerId: 'peer_a',
        deviceName: 'A',
        platform: 'android',
        ip: '127.0.0.1',
        httpPort: 8082,
        webSocketPort: 8082,
        availableChunks: {0, 1},
      );

      // Simultaneous peer order variation produces identical winner: 'peer_a'.
      final a1 = coord.assessRecoverability(
        fileId: 'f1',
        missingChunks: {0, 1},
        candidates: [pZ, pA],
      );
      final a2 = coord.assessRecoverability(
        fileId: 'f1',
        missingChunks: {0, 1},
        candidates: [pA, pZ],
      );
      expect(a1.electedCoordinatorPeerId, 'peer_a');
      expect(a2.electedCoordinatorPeerId, 'peer_a');

      expect(coord.beginRecovery(a1), isTrue);
      expect(coord.hasExhaustedRecoveryAttempts, isTrue);
      expect(coord.beginRecovery(a1), isFalse);
    });
  });

  group('Real loopback host-disconnection recovery (HOST -> A -> B)', () {
    test(
        'after HOST stops, late joiner B replicates manifest, syncs chunks from A, and completes SHA-256 verified file',
        () async {
      final payload = Uint8List.fromList(List.generate(8192, (i) => i % 251));
      final manifest =
          _buildManifest('file_host_loss_1', payload, 2048); // 4 chunks

      // Simulated original HOST H listening on loopback
      final hostServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final hostPort = hostServer.port;

      // Receiver A runs the real LocalServer, holds the verified file, and
      // replicates the manifest locally for late-joining peers.
      final receiverAFile = File('${tempDir.path}/receiver_a.bin');
      await receiverAFile.writeAsBytes(payload, flush: true);
      final receiverAServer = LocalServer();
      receiverAServer.clearReceivers(notify: false);
      receiverAServer.localPeerId = 'peer_a';
      final replService = ManifestReplicationService();
      final replicated = replService.replicateToLocalServer(
        server: receiverAServer,
        manifest: manifest,
        localFile: receiverAFile,
        batchId: 'batch_recovered_a',
      );
      expect(replicated, isTrue);
      for (int cid = 0; cid < manifest.chunkCount; cid++) {
        receiverAServer.markChunkAvailable(cid, fileId: manifest.fileId);
      }
      final peerAPort = await receiverAServer.start(preferredPort: 0);

      // Now HOST disconnects unexpectedly!
      await hostServer.close(force: true);

      final hostPeer = PeerInfo(
        peerId: 'host_h',
        deviceName: 'Host H',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: hostPort,
        webSocketPort: hostPort,
        connectionStatus: 'disconnected',
        availableChunks: {0, 1, 2, 3},
      );
      final peerA = PeerInfo(
        peerId: 'peer_a',
        deviceName: 'Receiver A',
        platform: 'android',
        ip: '127.0.0.1',
        httpPort: peerAPort,
        webSocketPort: peerAPort,
        availableChunks: <int>{},
      );

      // Late joiner Receiver B fetches manifest from Receiver A (not dead HOST!).
      final fetchedManifest = await replService.fetchManifestFromPeer(
        peer: peerA,
        fileId: manifest.fileId,
        expectedManifest: manifest,
      );
      expect(fetchedManifest, isNotNull);
      expect(
        ManifestReplicationService.areManifestsCompatible(
          manifest,
          fetchedManifest!,
        ),
        isTrue,
      );

      // Receiver B synchronizes chunk availability from Receiver A via GET /peer.
      final synced = await replService.syncPeerChunkAvailability(
        peer: peerA,
        manifest: fetchedManifest,
      );
      expect(synced, equals({0, 1, 2, 3}));

      // Deterministic recovery assessment confirms full recoverability via A.
      final recovery = HostRecoveryCoordinator(
        originalCoordinatorPeerId: 'host_h',
      );
      recovery.markHostDisconnected();
      final assessment = recovery.assessRecoverability(
        fileId: fetchedManifest.fileId,
        missingChunks: {0, 1, 2, 3},
        candidates: [hostPeer, peerA],
      );
      expect(assessment.canRecover, isTrue);
      expect(assessment.electedCoordinatorPeerId, 'peer_a');
      expect(recovery.beginRecovery(assessment), isTrue);

      // Receiver B downloads the complete file from Receiver A and verifies SHA-256.
      final receiverBFile = File('${tempDir.path}/receiver_b.bin');
      final engineB = TransferEngine(
        manifest: fetchedManifest,
        destinationFile: receiverBFile,
        swarmPeers: [hostPeer, peerA],
        localServer: receiverAServer,
        localPeerId: 'peer_b',
        coordinatorPeerId: assessment.electedCoordinatorPeerId!,
        concurrentWorkers: 2,
        scheduler: RoundRobinScheduler(),
        notifyCompletionOnFinish: false,
      );

      try {
        final ok = await engineB.start();
        expect(ok, isTrue);
        expect(engineB.status, TransferStatus.completed);
        expect(
          sha256.convert(await receiverBFile.readAsBytes()).toString(),
          manifest.fileSha256,
        );
        expect(engineB.peerChunkContributions['peer_a'], 4);
      } finally {
        await engineB.dispose();
        await receiverAServer.stop();
      }
    });
  });
}
