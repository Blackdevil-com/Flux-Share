import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/scheduler/ucb1_adaptive_scheduler.dart';

void main() {
  group('UCB1AdaptiveScheduler Tests', () {
    late UCB1AdaptiveScheduler scheduler;

    setUp(() {
      scheduler = UCB1AdaptiveScheduler(explorationConstant: 1.0);
    });

    test('Explores unseen peers first before exploiting known peers', () {
      final peerA = PeerInfo(
        peerId: 'peerA',
        deviceName: 'Fast Peer',
        platform: 'android',
        ip: '192.168.1.10',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0, 1},
        connectionStatus: 'available',
      );
      final peerB = PeerInfo(
        peerId: 'peerB',
        deviceName: 'Unseen Peer',
        platform: 'android',
        ip: '192.168.1.11',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0, 1},
        connectionStatus: 'available',
      );

      // Record 5 successful trials for peerA
      for (int i = 0; i < 5; i++) {
        scheduler.recordTransferResult(
          peerId: 'peerA',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 50),
        );
      }

      // peerB has 0 trials; UCB1 must assign +infinity score to peerB
      final scheduled = scheduler.schedule(
        missingChunks: {0, 1},
        candidates: [peerA, peerB],
      );

      expect(scheduled, isNotNull);
      expect(scheduled!.peer.peerId, equals('peerB'));
    });

    test('Favors higher throughput peer when both have been sampled', () {
      final fastPeer = PeerInfo(
        peerId: 'fastPeer',
        deviceName: 'Fast Peer',
        platform: 'android',
        ip: '192.168.1.10',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0},
        connectionStatus: 'available',
      );
      final slowPeer = PeerInfo(
        peerId: 'slowPeer',
        deviceName: 'Slow Peer',
        platform: 'ios',
        ip: '192.168.1.11',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0},
        connectionStatus: 'available',
      );

      // Fast peer: 10 MB/s (1MB in 100ms)
      scheduler.recordTransferResult(
        peerId: 'fastPeer',
        chunkId: 0,
        success: true,
        bytesTransferred: 1024 * 1024,
        duration: const Duration(milliseconds: 100),
      );

      // Slow peer: 1 MB/s (1MB in 1000ms)
      scheduler.recordTransferResult(
        peerId: 'slowPeer',
        chunkId: 0,
        success: true,
        bytesTransferred: 1024 * 1024,
        duration: const Duration(milliseconds: 1000),
      );

      final scheduled = scheduler.schedule(
        missingChunks: {0},
        candidates: [fastPeer, slowPeer],
      );

      expect(scheduled, isNotNull);
      expect(scheduled!.peer.peerId, equals('fastPeer'));
    });

    test('Penalizes failing peer and reroutes to healthier peer', () {
      final healthyPeer = PeerInfo(
        peerId: 'healthyPeer',
        deviceName: 'Healthy Peer',
        platform: 'android',
        ip: '192.168.1.10',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {1},
        connectionStatus: 'available',
      );
      final failingPeer = PeerInfo(
        peerId: 'failingPeer',
        deviceName: 'Failing Peer',
        platform: 'ios',
        ip: '192.168.1.11',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {1},
        connectionStatus: 'available',
      );

      // Sample both peers once so exploitation phase begins
      scheduler.recordTransferResult(
        peerId: 'healthyPeer',
        chunkId: 0,
        success: true,
        bytesTransferred: 1024 * 1024,
        duration: const Duration(milliseconds: 200),
      );

      scheduler.recordTransferResult(
        peerId: 'failingPeer',
        chunkId: 0,
        success: false,
        bytesTransferred: 0,
        duration: const Duration(milliseconds: 500),
      );

      final scheduled = scheduler.schedule(
        missingChunks: {1},
        candidates: [healthyPeer, failingPeer],
      );

      expect(scheduled, isNotNull);
      expect(scheduled!.peer.peerId, equals('healthyPeer'));
    });

    test('Skips disconnected peers regardless of past reward', () {
      final offlinePeer = PeerInfo(
        peerId: 'offlinePeer',
        deviceName: 'Offline Fast Peer',
        platform: 'android',
        ip: '192.168.1.10',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0},
        connectionStatus: 'disconnected',
      );

      scheduler.recordTransferResult(
        peerId: 'offlinePeer',
        chunkId: 0,
        success: true,
        bytesTransferred: 50 * 1024 * 1024,
        duration: const Duration(milliseconds: 10),
      );

      final scheduled = scheduler.schedule(
        missingChunks: {0},
        candidates: [offlinePeer],
      );

      expect(scheduled, isNull);
    });

    test('Authoritative default exploration constant is sqrt(2)', () {
      final defaultScheduler = UCB1AdaptiveScheduler();
      expect(defaultScheduler.explorationConstant, closeTo(1.41421356, 1e-8));
    });

    test('Adapts when a previously fast peer becomes slow', () {
      final adapted = UCB1AdaptiveScheduler(discountFactor: 0.85);
      final peerA = PeerInfo(
        peerId: 'peerA',
        deviceName: 'Peer A',
        platform: 'android',
        ip: '192.168.1.10',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0},
        connectionStatus: 'available',
      );
      final peerB = PeerInfo(
        peerId: 'peerB',
        deviceName: 'Peer B',
        platform: 'windows',
        ip: '192.168.1.11',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0},
        connectionStatus: 'available',
      );

      // Initially peerA is fast (10 MB/s), peerB is moderate (5 MB/s)
      for (int i = 0; i < 6; i++) {
        adapted.recordTransferResult(
          peerId: 'peerA',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 100),
        );
        adapted.recordTransferResult(
          peerId: 'peerB',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 200),
        );
      }
      expect(
        adapted.selectSource({0}, [peerA, peerB])?.peerId,
        equals('peerA'),
      );

      // Now peerA degrades sharply to 0.5 MB/s while peerB stays at 5 MB/s
      for (int i = 6; i < 18; i++) {
        adapted.recordTransferResult(
          peerId: 'peerA',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 2000),
        );
        adapted.recordTransferResult(
          peerId: 'peerB',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 200),
        );
      }

      expect(
        adapted.selectSource({0}, [peerA, peerB])?.peerId,
        equals('peerB'),
      );
    });

    test('Recovers when a previously slow peer improves', () {
      final adapted = UCB1AdaptiveScheduler(discountFactor: 0.85);
      final peerA = PeerInfo(
        peerId: 'peerA',
        deviceName: 'Peer A',
        platform: 'android',
        ip: '192.168.1.10',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0},
        connectionStatus: 'available',
      );
      final peerB = PeerInfo(
        peerId: 'peerB',
        deviceName: 'Peer B',
        platform: 'windows',
        ip: '192.168.1.11',
        httpPort: 8080,
        webSocketPort: 8081,
        availableChunks: {0},
        connectionStatus: 'available',
      );

      // Initially peerA is slow (0.5 MB/s), peerB is 4 MB/s
      for (int i = 0; i < 6; i++) {
        adapted.recordTransferResult(
          peerId: 'peerA',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 2000),
        );
        adapted.recordTransferResult(
          peerId: 'peerB',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 250),
        );
      }
      expect(
        adapted.selectSource({0}, [peerA, peerB])?.peerId,
        equals('peerB'),
      );

      // peerA improves to 12 MB/s
      for (int i = 6; i < 18; i++) {
        adapted.recordTransferResult(
          peerId: 'peerA',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 83),
        );
        adapted.recordTransferResult(
          peerId: 'peerB',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 250),
        );
      }

      expect(
        adapted.selectSource({0}, [peerA, peerB])?.peerId,
        equals('peerA'),
      );
    });

    test('Adaptive normalization separates rewards on slow and fast networks',
        () {
      final slowScheduler = UCB1AdaptiveScheduler();
      slowScheduler.recordTransferResult(
        peerId: 'slow1',
        chunkId: 0,
        success: true,
        bytesTransferred: 1024 * 1024,
        duration: const Duration(milliseconds: 2000), // 0.5 MB/s
      );
      slowScheduler.recordTransferResult(
        peerId: 'slow2',
        chunkId: 1,
        success: true,
        bytesTransferred: 1024 * 1024,
        duration: const Duration(milliseconds: 500), // 2.0 MB/s
      );
      expect(
        slowScheduler.peerStats['slow2']!.meanReward -
            slowScheduler.peerStats['slow1']!.meanReward,
        greaterThan(0.4),
      );

      final fastScheduler = UCB1AdaptiveScheduler();
      fastScheduler.recordTransferResult(
        peerId: 'fast2',
        chunkId: 0,
        success: true,
        bytesTransferred: 80 * 1024 * 1024,
        duration: const Duration(seconds: 1), // 80 MB/s sets peak > 40 MB/s
      );
      fastScheduler.recordTransferResult(
        peerId: 'fast1',
        chunkId: 1,
        success: true,
        bytesTransferred: 20 * 1024 * 1024,
        duration: const Duration(seconds: 1), // 20 MB/s -> ~0.25 reward
      );
      expect(fastScheduler.observedPeakThroughputMbPerSec, greaterThan(40.0));
      expect(
        fastScheduler.peerStats['fast2']!.meanReward,
        greaterThan(fastScheduler.peerStats['fast1']!.meanReward),
      );
    });

    test('Classifies failure kinds and applies differentiated penalties', () {
      expect(
        UCB1AdaptiveScheduler.classifyFailure('HTTP 404 chunk not found'),
        TransferFailureKind.missingChunk,
      );
      expect(
        UCB1AdaptiveScheduler.classifyFailure('Request timed out after 5s'),
        TransferFailureKind.timeout,
      );
      expect(
        UCB1AdaptiveScheduler.classifyFailure('Socket connection refused'),
        TransferFailureKind.connectionFailure,
      );
      expect(
        UCB1AdaptiveScheduler.classifyFailure('Peer disconnected unexpectedly'),
        TransferFailureKind.peerDisconnected,
      );
      expect(
        UCB1AdaptiveScheduler.classifyFailure('SHA-256 hash mismatch'),
        TransferFailureKind.hashMismatch,
      );

      final s = UCB1AdaptiveScheduler();
      expect(
        s.penaltyForFailure(TransferFailureKind.missingChunk),
        greaterThan(s.penaltyForFailure(TransferFailureKind.connectionFailure)),
      );
      expect(
        s.penaltyForFailure(TransferFailureKind.connectionFailure),
        greaterThan(s.penaltyForFailure(TransferFailureKind.hashMismatch)),
      );
    });

    test(
        'Repeated failures penalize strongly without permanently excluding peer',
        () {
      final s = UCB1AdaptiveScheduler(discountFactor: 0.85);
      for (int i = 0; i < 4; i++) {
        s.recordTransferResult(
          peerId: 'flaky',
          chunkId: i,
          success: false,
          bytesTransferred: 0,
          duration: Duration.zero,
          errorMessage: 'SHA-256 hash mismatch',
        );
      }
      expect(s.peerStats['flaky']!.consecutiveFailures, 4);
      final scoreAfterFailures = s.calculateUCBScore('flaky');
      expect(scoreAfterFailures, lessThan(0.5));
      expect(scoreAfterFailures.isFinite, isTrue);

      // Healthy peer serves many chunks while flaky peer rests; discounting
      // ensures flaky peer remains recoverable with a finite, rising score.
      for (int i = 4; i < 30; i++) {
        s.recordTransferResult(
          peerId: 'healthy',
          chunkId: i,
          success: true,
          bytesTransferred: 1024 * 1024,
          duration: const Duration(milliseconds: 200),
        );
      }
      expect(s.calculateUCBScore('flaky'), greaterThan(scoreAfterFailures));

      // Once flaky succeeds again, consecutiveFailures resets.
      s.recordTransferResult(
        peerId: 'flaky',
        chunkId: 31,
        success: true,
        bytesTransferred: 1024 * 1024,
        duration: const Duration(milliseconds: 200),
      );
      expect(s.peerStats['flaky']!.consecutiveFailures, 0);
    });

    test('Handles invalid samples and maintains numerical stability', () {
      final s = UCB1AdaptiveScheduler();
      s.recordTransferResult(
        peerId: 'zeroDur',
        chunkId: 0,
        success: true,
        bytesTransferred: 1024,
        duration: Duration.zero,
      );
      s.recordTransferResult(
        peerId: 'zeroBytes',
        chunkId: 1,
        success: true,
        bytesTransferred: 0,
        duration: const Duration(milliseconds: 100),
      );

      final scoreA = s.calculateUCBScore('zeroDur');
      final scoreB = s.calculateUCBScore('zeroBytes');
      expect(scoreA.isFinite, isTrue);
      expect(scoreA.isNaN, isFalse);
      expect(scoreB.isFinite, isTrue);
      expect(scoreB.isNaN, isFalse);
      expect(s.peerStats['zeroDur']!.meanReward, closeTo(0.1, 1e-6));
    });
  });
}
