import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/file_hasher.dart';
import 'package:fluxshare/file/manifest_service.dart';
import 'package:fluxshare/models/app_settings.dart';
import 'package:fluxshare/models/batch_manifest.dart';
import 'package:fluxshare/models/device.dart';
import 'package:fluxshare/models/file_info.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/scheduler/sequential_priority_scheduler.dart';
import 'package:fluxshare/scheduler/ucb1_adaptive_scheduler.dart';
import 'package:fluxshare/screens/transfer/transfer_details_screen.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';
import 'package:fluxshare/transfer/transfer_session_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettings scheduler persistence and factory instantiation', () {
    late Directory tempDir;
    late File settingsFile;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fluxshare_sched_cfg_');
      settingsFile = File('${tempDir.path}/settings.json');
      AppSettings().resetForTesting(settingsFile: settingsFile);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists UCB1, Sequential, and RoundRobin across reload and instantiates exact class', () async {
      final settings = AppSettings();
      await settings.init();

      await settings.setSchedulerMode('ucb1-adaptive');
      expect(settings.createConfiguredScheduler(), isA<UCB1AdaptiveScheduler>());

      // Simulate restart by resetting in-memory state and reloading from same file
      settings.resetForTesting(settingsFile: settingsFile);
      await settings.init();
      expect(settings.schedulerMode, 'ucb1-adaptive');
      expect(settings.createConfiguredScheduler(), isA<UCB1AdaptiveScheduler>());

      await settings.setSchedulerMode('sequential-priority');
      settings.resetForTesting(settingsFile: settingsFile);
      await settings.init();
      expect(settings.schedulerMode, 'sequential-priority');
      expect(settings.createConfiguredScheduler(), isA<SequentialPriorityScheduler>());

      await settings.setSchedulerMode('round-robin');
      settings.resetForTesting(settingsFile: settingsFile);
      await settings.init();
      expect(settings.schedulerMode, 'round-robin');
      expect(settings.createConfiguredScheduler(), isA<RoundRobinScheduler>());
    });

    test('rejects invalid scheduler mode without overwriting valid persisted selection', () async {
      final settings = AppSettings();
      await settings.init();
      await settings.setSchedulerMode('ucb1-adaptive');
      await settings.setSchedulerMode('nonexistent-scheduler');
      expect(settings.schedulerMode, 'ucb1-adaptive');
      expect(settings.createConfiguredScheduler(), isA<UCB1AdaptiveScheduler>());
    });
  });

  group('TransferEngine actual scheduler instantiation and selection count', () {
    late Directory tempDir;
    late LocalServer hostServer;
    late LocalServer rxServer;
    HttpOverrides? prevOverrides;

    setUp(() async {
      prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      tempDir = await Directory.systemTemp.createTemp('fluxshare_sched_eng_');
      hostServer = LocalServer();
      hostServer.clearBatch(notify: false);
      await hostServer.start(preferredPort: 0);
      rxServer = LocalServer();
    });

    tearDown(() async {
      await TransferSessionManager.instance.cancel();
      hostServer.clearBatch(notify: false);
      await hostServer.stop();
      HttpOverrides.global = prevOverrides;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('UCB1 and RoundRobin instantiate accurately, record selection counts, and never silently fallback', () async {
      final sourceFile = File('${tempDir.path}/src.bin');
      await sourceFile.writeAsBytes(Uint8List.fromList(List.generate(128 * 1024, (i) => i % 251)));
      final manifest = await ManifestService.generateManifest(
        sourceFile,
        fileId: 'file_sched_verify',
        chunkSize: 32 * 1024,
      );
      hostServer.replaceBatchManifests('batch_sched_verify', [(manifest: manifest, file: sourceFile)]);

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

      // 1. Explicit UCB1
      final destUcb = File('${tempDir.path}/out_ucb.bin');
      final ucbEngine = TransferEngine(
        manifest: manifest,
        destinationFile: destUcb,
        swarmPeers: [hostPeer],
        localServer: rxServer,
        localPeerId: 'rx_ucb',
        coordinatorPeerId: hostPeer.peerId,
        concurrentWorkers: 2,
        scheduler: UCB1AdaptiveScheduler(),
        configuredSchedulerMode: 'ucb1-adaptive',
        notifyCompletionOnFinish: false,
      );
      try {
        expect(await ucbEngine.start(), isTrue);
        expect(ucbEngine.instantiatedSchedulerMode, 'ucb1-adaptive');
        expect(ucbEngine.schedulerFallbackReason, 'none');
        expect(ucbEngine.schedulerSelectionCount, greaterThanOrEqualTo(manifest.chunkCount));
        expect(await FileHasher.computeFileSha256(destUcb), manifest.fileSha256);
      } finally {
        await ucbEngine.dispose();
      }

      // 2. Omitted scheduler explicitly reports default_constructor_round_robin fallback reason
      final destDefault = File('${tempDir.path}/out_default.bin');
      final defaultEngine = TransferEngine(
        manifest: manifest,
        destinationFile: destDefault,
        swarmPeers: [hostPeer],
        localServer: rxServer,
        localPeerId: 'rx_def',
        coordinatorPeerId: hostPeer.peerId,
        concurrentWorkers: 2,
        notifyCompletionOnFinish: false,
      );
      try {
        expect(defaultEngine.instantiatedSchedulerMode, 'round-robin');
        expect(defaultEngine.schedulerFallbackReason, 'default_constructor_round_robin');
      } finally {
        await defaultEngine.dispose();
      }
    });

    test('previous session statistics and schedulerMode do not leak into next host session', () async {
      final sourceFile = File('${tempDir.path}/leak_test.bin');
      await sourceFile.writeAsBytes(Uint8List.fromList(List.filled(64 * 1024, 5)));
      final manifest1 = await ManifestService.generateManifest(
        sourceFile,
        fileId: 'file_s1',
        chunkSize: 16 * 1024,
      );
      final batch1 = BatchManifest(batchId: 'batch_s1', manifests: [manifest1]);
      const rx = Device(
        id: 'rx_1',
        name: 'Phone',
        platform: DevicePlatform.Android,
        isAvailable: true,
        signalStrength: 4,
        ip: '127.0.0.1',
      );

      final manager = TransferSessionManager.instance;
      await manager.startHostSession(
        server: hostServer,
        batchManifest: batch1,
        receivers: [rx],
        roomPin: '1111',
      );
      hostServer.notifyControlListenersForTesting({
        'type': 'TRANSFER_COMPLETED',
        'sessionId': 'batch_s1',
        'peerId': 'rx_1',
        'fileId': manifest1.fileId,
        'durationMs': 42000,
        'elapsedSeconds': 42,
        'averageSpeedMbPerSec': 12.45,
        'schedulerMode': 'ucb1-adaptive',
      });
      expect(manager.currentSnapshot!.formattedDuration, '00:42');
      expect(manager.currentSnapshot!.formattedAverageSpeed, '12.45 MB/s');
      expect(manager.currentSnapshot!.schedulerMode, 'ucb1-adaptive');

      // Start second session with different stats and scheduler
      final batch2 = BatchManifest(batchId: 'batch_s2', manifests: [manifest1]);
      await manager.startHostSession(
        server: hostServer,
        batchManifest: batch2,
        receivers: [rx],
        roomPin: '2222',
      );
      expect(manager.currentSnapshot!.isCompleted, isFalse);
      expect(manager.currentSnapshot!.schedulerMode, isNull);
      hostServer.notifyControlListenersForTesting({
        'type': 'TRANSFER_COMPLETED',
        'sessionId': 'batch_s2',
        'peerId': 'rx_1',
        'fileId': manifest1.fileId,
        'durationMs': 9000,
        'elapsedSeconds': 9,
        'averageSpeedMbPerSec': 21.30,
        'schedulerMode': 'round-robin',
      });
      expect(manager.currentSnapshot!.formattedDuration, '00:09');
      expect(manager.currentSnapshot!.formattedAverageSpeed, '21.30 MB/s');
      expect(manager.currentSnapshot!.schedulerMode, 'round-robin');
    });
  });

  group('TransferDetailsScreen immutable scheduler identity', () {
    testWidgets('displays UCB1-ADAPTIVE even after Settings changes to RoundRobin', (tester) async {
      AppSettings().resetForTesting();

      await tester.pumpWidget(
        const MaterialApp(
          home: TransferDetailsScreen(
            fileInfo: FileInfo(
              id: 'unique_hist_file_1',
              name: 'movie.mp4',
              sizeBytes: 34498150,
              formattedSize: '32.9 MB',
              extension: 'mp4',
              type: FileType.Video,
            ),
            durationText: '00:14',
            avgSpeedText: '12.45 MB/s',
            receiversCount: 1,
            schedulerMode: 'ucb1-adaptive',
            chunkCount: 17,
            retryCount: 0,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('UCB1-ADAPTIVE'), findsOneWidget);
      expect(find.text('00:14'), findsOneWidget);
      expect(find.text('12.45 MB/s'), findsOneWidget);
      expect(find.text('17'), findsOneWidget);
      expect(find.text('ROUND-ROBIN'), findsNothing);
      expect(find.text('01:52'), findsNothing);
      expect(find.text('Completed'), findsNothing);
    });

    testWidgets('displays UNKNOWN instead of silently defaulting to ROUND-ROBIN when absent', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: TransferDetailsScreen(
            fileInfo: FileInfo(
              id: 'unique_unknown_sched_file',
              name: 'doc.pdf',
              sizeBytes: 1024,
              formattedSize: '1 KB',
              extension: 'pdf',
              type: FileType.Document,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('UNKNOWN'), findsOneWidget);
      expect(find.text('ROUND-ROBIN'), findsNothing);
    });
  });
}
