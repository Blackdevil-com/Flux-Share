import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/models/transfer_failure_reason.dart';
import 'package:fluxshare/transfer/peer_concurrency_manager.dart';

void main() {
  group('PeerConcurrencyManager Tests (AIMD & Cooldown)', () {
    late PeerConcurrencyManager manager;

    setUp(() {
      manager = PeerConcurrencyManager(
        minConcurrency: 1,
        maxConcurrency: 8,
        failureCooldownThreshold: 3,
        cooldownDuration: const Duration(seconds: 10),
      );
    });

    test('Initial allowed concurrency starts at 2', () {
      expect(manager.getAllowedConcurrency('peer_1'), equals(2));
      expect(manager.canRequestFrom('peer_1'), isTrue);
    });

    test('Additive Increase raises concurrency after consecutive successes',
        () {
      manager.markRequestStarted('peer_1');
      manager.markRequestSuccess('peer_1');

      manager.markRequestStarted('peer_1');
      manager.markRequestSuccess('peer_1');

      // Concurrency increases from 2 to 3
      expect(manager.getAllowedConcurrency('peer_1'), equals(3));
    });

    test('Multiplicative Decrease cuts concurrency in half on failure', () {
      // Raise to 4 first
      manager.markRequestStarted('peer_1');
      manager.markRequestSuccess('peer_1');
      manager.markRequestStarted('peer_1');
      manager.markRequestSuccess('peer_1');
      manager.markRequestStarted('peer_1');
      manager.markRequestSuccess('peer_1');
      manager.markRequestStarted('peer_1');
      manager.markRequestSuccess('peer_1');

      expect(manager.getAllowedConcurrency('peer_1'), equals(4));

      // Failure occurs
      manager.markRequestStarted('peer_1');
      manager.markRequestFailure('peer_1');

      // 4 ~/ 2 = 2
      expect(manager.getAllowedConcurrency('peer_1'), equals(2));
    });

    test('Three consecutive failures trigger peer cooldown', () {
      manager.markRequestStarted('peer_1');
      manager.markRequestFailure('peer_1');

      manager.markRequestStarted('peer_1');
      manager.markRequestFailure('peer_1');

      manager.markRequestStarted('peer_1');
      manager.markRequestFailure('peer_1');

      expect(manager.canRequestFrom('peer_1'), isFalse);

      final peer = PeerInfo(
        peerId: 'peer_1',
        deviceName: 'Phone 1',
        platform: 'android',
        ip: '192.168.1.10',
        httpPort: 8080,
        webSocketPort: 8080,
      );

      final available = manager.filterAvailableCandidates([peer]);
      expect(available, isEmpty);
    });

    test(
        'Saturated peer with inFlight == allowedConcurrency cannot accept more',
        () {
      // Allowed is 2
      manager.markRequestStarted('peer_1');
      manager.markRequestStarted('peer_1');

      expect(manager.canRequestFrom('peer_1'), isFalse);

      // Once one finishes, can request again
      manager.markRequestSuccess('peer_1');
      expect(manager.canRequestFrom('peer_1'), isTrue);
    });

    test('Respects min, max, and clamped initial concurrency limits', () {
      final bounded = PeerConcurrencyManager(
        minConcurrency: 2,
        maxConcurrency: 4,
        initialConcurrency: 10, // clamped to max 4
      );
      expect(bounded.getAllowedConcurrency('p'), 4);

      for (int i = 0; i < 6; i++) {
        bounded.markRequestStarted('p');
        bounded.markRequestSuccess('p');
      }
      expect(bounded.getAllowedConcurrency('p'), 4);

      for (int i = 0; i < 6; i++) {
        bounded.markRequestStarted('p');
        bounded.markRequestFailure(
          'p',
          failureReason: TransferFailureReason.timeoutBody,
        );
      }
      expect(bounded.getAllowedConcurrency('p'), 2);
    });

    test('Timeout triggers multiplicative decrease', () {
      for (int i = 0; i < 4; i++) {
        manager.markRequestStarted('peer_1');
        manager.markRequestSuccess('peer_1');
      }
      expect(manager.getAllowedConcurrency('peer_1'), 4);

      manager.markRequestStarted('peer_1');
      manager.markRequestFailure(
        'peer_1',
        failureReason: TransferFailureReason.timeoutHeaders,
      );
      expect(manager.getAllowedConcurrency('peer_1'), 2);
    });

    test('HTTP 404 / missing chunk does not reduce concurrency or cooldown',
        () {
      for (int i = 0; i < 4; i++) {
        manager.markRequestStarted('peer_1');
        manager.markRequestSuccess('peer_1');
      }
      expect(manager.getAllowedConcurrency('peer_1'), 4);

      for (int i = 0; i < 5; i++) {
        manager.markRequestStarted('peer_1');
        manager.markRequestFailure(
          'peer_1',
          failureReason: TransferFailureReason.notFound,
        );
      }
      expect(manager.getAllowedConcurrency('peer_1'), 4);
      expect(manager.getNonCongestionFailures('peer_1'), 5);
      expect(manager.isInCooldown('peer_1'), isFalse);
    });

    test(
        'Hash mismatch cools down repeated failures without halving link limit',
        () {
      for (int i = 0; i < 4; i++) {
        manager.markRequestStarted('peer_1');
        manager.markRequestSuccess('peer_1');
      }
      expect(manager.getAllowedConcurrency('peer_1'), 4);

      for (int i = 0; i < 3; i++) {
        manager.markRequestStarted('peer_1');
        manager.markRequestFailure(
          'peer_1',
          failureReason: TransferFailureReason.sha256Mismatch,
        );
      }
      expect(manager.getAllowedConcurrency('peer_1'), 4);
      expect(manager.isInCooldown('peer_1'), isTrue);
    });

    test('Local/cancelled failures release slot without penalizing peer', () {
      manager.markRequestStarted('peer_1');
      manager.markRequestFailure(
        'peer_1',
        failureReason: TransferFailureReason.cancelled,
      );
      expect(manager.getInFlightCount('peer_1'), 0);
      expect(manager.getAllowedConcurrency('peer_1'), 2);
      expect(manager.getConsecutiveFailures('peer_1'), 0);
    });

    test('Disconnected peer is filtered out regardless of allowed concurrency',
        () {
      final disconnected = PeerInfo(
        peerId: 'peer_disc',
        deviceName: 'Dropped',
        platform: 'android',
        ip: '192.168.1.99',
        httpPort: 8080,
        webSocketPort: 8080,
        connectionStatus: 'disconnected',
      );
      expect(manager.filterAvailableCandidates([disconnected]), isEmpty);
    });

    test(
        'Cooldown uses bounded exponential backoff, expires, and resets on success',
        () {
      var nowMillis = 100000;
      final clocked = PeerConcurrencyManager(
        failureCooldownThreshold: 3,
        cooldownDuration: const Duration(seconds: 10),
        maxCooldownDuration: const Duration(seconds: 25),
        clockMillis: () => nowMillis,
      );

      // 1st cooldown: 10s
      for (int i = 0; i < 3; i++) {
        clocked.markRequestStarted('p');
        clocked.markRequestFailure(
          'p',
          failureReason: TransferFailureReason.connectionRefused,
        );
      }
      expect(clocked.remainingCooldown('p'), const Duration(seconds: 10));
      expect(clocked.canRequestFrom('p'), isFalse);

      nowMillis += 10000;
      expect(clocked.canRequestFrom('p'), isTrue);

      // 2nd cooldown without success: 20s
      for (int i = 0; i < 3; i++) {
        clocked.markRequestStarted('p');
        clocked.markRequestFailure(
          'p',
          failureReason: TransferFailureReason.connectionRefused,
        );
      }
      expect(clocked.remainingCooldown('p'), const Duration(seconds: 20));
      nowMillis += 20000;
      expect(clocked.canRequestFrom('p'), isTrue);

      // 3rd cooldown capped at maxCooldownDuration (25s)
      for (int i = 0; i < 3; i++) {
        clocked.markRequestStarted('p');
        clocked.markRequestFailure(
          'p',
          failureReason: TransferFailureReason.connectionRefused,
        );
      }
      expect(clocked.remainingCooldown('p'), const Duration(seconds: 25));

      // Success after expiry resets cooldownCount back to 0
      nowMillis += 25000;
      clocked.markRequestStarted('p');
      clocked.markRequestSuccess('p');
      expect(clocked.getCooldownCount('p'), 0);
      expect(clocked.getConsecutiveFailures('p'), 0);
    });

    test('Concurrent feedback keeps inFlightCount non-negative and bounded',
        () {
      manager.markRequestStarted('peer_1');
      manager.markRequestSuccess('peer_1');
      manager.markRequestSuccess('peer_1');
      manager.markRequestFailure(
        'peer_1',
        failureReason: TransferFailureReason.timeoutConnection,
      );
      expect(manager.getInFlightCount('peer_1'), 0);
      expect(manager.getAllowedConcurrency('peer_1'), greaterThanOrEqualTo(1));
    });
  });
}
