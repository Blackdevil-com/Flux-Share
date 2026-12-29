import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/ai/ai_service.dart';
import 'package:fluxshare/file/file_hasher.dart';
import 'package:fluxshare/file/manifest_service.dart';
import 'package:fluxshare/models/batch_manifest.dart';
import 'package:fluxshare/models/device.dart';
import 'package:fluxshare/models/file_info.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/models/transfer.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/protocol/protocol_constants.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/scheduler/sequential_priority_scheduler.dart';
import 'package:fluxshare/scheduler/ucb1_adaptive_scheduler.dart';
import 'package:fluxshare/screens/transfer/transfer_complete_screen.dart';
import 'package:fluxshare/screens/transfer/transfer_details_screen.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';
import 'package:fluxshare/transfer/transfer_session_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await AIService().init();
  });

  group('Transfer Statistics formatting and calculations', () {
    test('formatDurationSeconds formats zero, seconds, minutes, and hours', () {
      expect(TransferProgressSnapshot.formatDurationSeconds(0), '00:00');
      expect(TransferProgressSnapshot.formatDurationSeconds(-5), '00:00');
      expect(TransferProgressSnapshot.formatDurationSeconds(9), '00:09');
      expect(TransferProgressSnapshot.formatDurationSeconds(75), '01:15');
      expect(TransferProgressSnapshot.formatDurationSeconds(112), '01:52');
      expect(TransferProgressSnapshot.formatDurationSeconds(3661), '1:01:01');
    });

    test('computeAverageSpeedMbPerSec computes real MB/s and guards zero duration', () {
      const twoMb = 2 * 1024 * 1024;
      expect(
        TransferProgressSnapshot.computeAverageSpeedMbPerSec(
          totalBytes: twoMb,
          elapsed: const Duration(seconds: 2),
        ),
        closeTo(1.0, 0.001),
      );
      expect(
        TransferProgressSnapshot.computeAverageSpeedMbPerSec(
          totalBytes: twoMb,
          elapsed: Duration.zero,
          fallbackSpeedMbPerSec: 12.5,
        ),
        closeTo(12.5, 0.001),
      );
      expect(
        TransferProgressSnapshot.computeAverageSpeedMbPerSec(
          totalBytes: twoMb,
          elapsed: Duration.zero,
        ),
        0.0,
      );
      expect(
        TransferProgressSnapshot.computeAverageSpeedMbPerSec(
          totalBytes: 0,
          elapsed: const Duration(seconds: 5),
        ),
        0.0,
      );
    });

    test('TransferCompleteScreen and TransferDetailsScreen do not default to mock 01:52 or 42 MB/s', () {
      const complete = TransferCompleteScreen();
      expect(complete.durationText, isNot('01:52'));
      expect(complete.avgSpeedText, isNot('42 MB/s'));
      expect(complete.avgSpeedText, isNot('Completed'));
      expect(complete.chunkCount, 0);

      const details = TransferDetailsScreen();
      expect(details.durationText, isNot('01:52'));
      expect(details.avgSpeedText, isNot('42 MB/s'));
    });

    testWidgets('TransferCompleteScreen displays dynamic duration and numerical MB/s', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: TransferCompleteScreen(
            fileInfo: FileInfo(
              id: 'test_video',
              name: 'clip.mp4',
              sizeBytes: 146 * 1024 * 1024,
              formattedSize: '146.0 MB',
              extension: 'mp4',
              type: FileType.Video,
            ),
            receiversCount: 2,
            durationText: '00:18',
            avgSpeedText: '8.1 MB/s',
            chunkCount: 147,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('00:18'), findsOneWidget);
      expect(find.text('8.1 MB/s'), findsOneWidget);
      expect(find.text('01:52'), findsNothing);
      expect(find.text('Completed'), findsNothing);
    });
  });

  group('Sender Pause hardening and completed host snapshot stats', () {
    late LocalServer server;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fluxshare_pause_stats_');
      server = LocalServer();
      server.clearBatch(notify: false);
      await server.start(preferredPort: 0);
    });

    tearDown(() async {
      await TransferSessionManager.instance.cancel();
      server.clearBatch(notify: false);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('pause persists across TRANSFER_PROGRESS and ignores self-echoed TRANSFER_RESUMED', () async {
      final sourceFile = File('${tempDir.path}/sample.bin');
      await sourceFile.writeAsBytes(Uint8List.fromList(List.filled(1024 * 64, 7)));
      final manifest = await ManifestService.generateManifest(
        sourceFile,
        fileId: 'file_pause_test',
        chunkSize: 16 * 1024,
      );
      server.replaceBatchManifests('batch_pause_test', [(manifest: manifest, file: sourceFile)]);

      final batchManifest = BatchManifest(batchId: 'batch_pause_test', manifests: [manifest]);
      const receiver = Device(
        id: 'peer_receiver_1',
        name: 'Android Phone',
        platform: DevicePlatform.Android,
        isAvailable: true,
        signalStrength: 4,
        ip: '127.0.0.1',
      );

      final manager = TransferSessionManager.instance;
      await manager.startHostSession(
        server: server,
        batchManifest: batchManifest,
        receivers: [receiver],
        roomPin: '1234',
      );

      manager.pause();
      expect(manager.isPaused, isTrue);
      expect(manager.currentSnapshot!.status, TransferStatus.paused);

      // Incoming TRANSFER_PROGRESS while paused must NOT revert paused state.
      server.notifyControlListenersForTesting({
        'type': 'TRANSFER_PROGRESS',
        'sessionId': 'batch_pause_test',
        'peerId': 'peer_receiver_1',
        'percent': 25.0,
        'bytesTransferred': 16 * 1024,
        'speedMbPerSec': 5.0,
      });
      expect(manager.isPaused, isTrue);
      expect(manager.currentSnapshot!.status, TransferStatus.paused);

      // Self-echoed TRANSFER_RESUMED from local host must NOT revert paused state.
      server.notifyControlListenersForTesting({
        'type': WsEventTypes.transferResumed,
        'sessionId': 'batch_pause_test',
        'peerId': server.localPeerId,
      });
      expect(manager.isPaused, isTrue);
      expect(manager.currentSnapshot!.status, TransferStatus.paused);

      // Explicit resume transitions back to transferring.
      manager.resume();
      expect(manager.isPaused, isFalse);
      expect(manager.currentSnapshot!.status, TransferStatus.transferring);

      // Simulate completion and verify average speed stays positive (not zeroed to "Completed").
      await Future<void>.delayed(const Duration(milliseconds: 50));
      server.notifyControlListenersForTesting({
        'type': 'TRANSFER_COMPLETED',
        'sessionId': 'batch_pause_test',
        'peerId': 'peer_receiver_1',
        'fileId': manifest.fileId,
      });

      final snap = manager.currentSnapshot!;
      expect(snap.isCompleted, isTrue);
      expect(snap.speedMbPerSec, 0.0);
      expect(snap.averageSpeedMbPerSec, greaterThan(0.0));
      expect(snap.formattedAverageSpeed, endsWith('MB/s'));
      expect(snap.formattedAverageSpeed, isNot('Completed'));
    });

    test('sender adopts confirmed receiver duration and average speed from TRANSFER_COMPLETED', () async {
      final sourceFile = File('${tempDir.path}/stats_sync.bin');
      await sourceFile.writeAsBytes(Uint8List.fromList(List.filled(1024 * 64, 9)));
      final manifest = await ManifestService.generateManifest(
        sourceFile,
        fileId: 'file_stats_sync',
        chunkSize: 16 * 1024,
      );
      server.replaceBatchManifests('batch_stats_sync', [(manifest: manifest, file: sourceFile)]);
      final batchManifest = BatchManifest(batchId: 'batch_stats_sync', manifests: [manifest]);
      const receiver = Device(
        id: 'peer_rx_stats',
        name: 'Android Receiver',
        platform: DevicePlatform.Android,
        isAvailable: true,
        signalStrength: 4,
        ip: '127.0.0.1',
      );

      final manager = TransferSessionManager.instance;
      await manager.startHostSession(
        server: server,
        batchManifest: batchManifest,
        receivers: [receiver],
        roomPin: '5678',
      );

      // Sender must NOT complete before receiver confirms 100% + verified bytes.
      expect(manager.currentSnapshot!.isCompleted, isFalse);

      server.notifyControlListenersForTesting({
        'type': 'TRANSFER_COMPLETED',
        'sessionId': 'batch_stats_sync',
        'peerId': 'peer_rx_stats',
        'fileId': manifest.fileId,
        'durationMs': 18500,
        'elapsedSeconds': 18,
        'averageSpeedMbPerSec': 8.2,
      });

      final snap = manager.currentSnapshot!;
      expect(snap.isCompleted, isTrue);
      expect(snap.elapsedSeconds, 18);
      expect(snap.formattedDuration, '00:18');
      expect(snap.averageSpeedMbPerSec, closeTo(8.2, 0.001));
      expect(snap.formattedAverageSpeed, '8.20 MB/s');
    });
  });

  group('Scheduler parity: UCB1 vs Sequential vs RoundRobin loopback transfer', () {
    late Directory tempDir;
    late LocalServer hostServer;
    late LocalServer receiverServer;
    HttpOverrides? previousOverrides;

    setUp(() async {
      previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      tempDir = await Directory.systemTemp.createTemp('fluxshare_sched_parity_');
      hostServer = LocalServer();
      hostServer.clearBatch(notify: false);
      await hostServer.start(preferredPort: 0);
      receiverServer = LocalServer();
    });

    tearDown(() async {
      hostServer.clearBatch(notify: false);
      await hostServer.stop();
      HttpOverrides.global = previousOverrides;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('UCB1, SequentialPriority, and RoundRobin complete identically with SHA-256 verification and no 404', () async {
      final payload = Uint8List.fromList(List.generate(256 * 1024, (i) => i % 251));
      final sourceFile = File('${tempDir.path}/payload.bin');
      await sourceFile.writeAsBytes(payload);
      final manifest = await ManifestService.generateManifest(
        sourceFile,
        fileId: 'file_sched_parity',
        chunkSize: 32 * 1024,
      );

      final schedulers = [
        (name: 'sequential', scheduler: SequentialPriorityScheduler()),
        (name: 'round-robin', scheduler: RoundRobinScheduler()),
        (name: 'ucb1', scheduler: UCB1AdaptiveScheduler()),
      ];

      for (final entry in schedulers) {
        hostServer.replaceBatchManifests(
          'batch_${entry.name}',
          [(manifest: manifest, file: sourceFile)],
        );
        final destFile = File('${tempDir.path}/out_${entry.name}.bin');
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

        final engine = TransferEngine(
          manifest: manifest,
          destinationFile: destFile,
          swarmPeers: [hostPeer],
          localServer: receiverServer,
          localPeerId: 'rx_${entry.name}',
          coordinatorPeerId: hostPeer.peerId,
          concurrentWorkers: 4,
          scheduler: entry.scheduler,
          notifyCompletionOnFinish: false,
        );

        try {
          final ok = await engine.start();
          expect(ok, isTrue, reason: '${entry.name} transfer failed: ${engine.lastErrorMessage}');
          expect(engine.lastErrorMessage, isNull);
          expect(
            await FileHasher.computeFileSha256(destFile),
            manifest.fileSha256,
            reason: '${entry.name} SHA-256 mismatch',
          );
        } finally {
          await engine.dispose();
        }
      }
    });
  });
}
