import 'dart:math';
import '../models/peer.dart';
import '../models/transfer_failure_reason.dart';

class PeerConcurrencyState {
  final String peerId;
  int allowedConcurrency;
  int inFlightCount;
  int consecutiveFailures;
  int nonCongestionFailures;
  int successStreak;
  int cooldownUntilMillis;
  int cooldownCount;

  PeerConcurrencyState({
    required this.peerId,
    this.allowedConcurrency = 2,
    this.inFlightCount = 0,
    this.consecutiveFailures = 0,
    this.nonCongestionFailures = 0,
    this.successStreak = 0,
    this.cooldownUntilMillis = 0,
    this.cooldownCount = 0,
  });
}

/// Transport-layer AIMD congestion control & cooldown manager.
/// Adjusts per-peer in-flight limits adaptively without touching peer-selection
/// scoring (UCB1).
class PeerConcurrencyManager {
  final Map<String, PeerConcurrencyState> _peerStates = {};
  final int minConcurrency;
  final int maxConcurrency;
  final int initialConcurrency;
  final int failureCooldownThreshold;
  final Duration cooldownDuration;
  final Duration maxCooldownDuration;
  final int successStreakForIncrease;
  final int Function() _clockMillis;

  PeerConcurrencyManager({
    this.minConcurrency = 1,
    this.maxConcurrency = 8,
    int initialConcurrency = 2,
    this.failureCooldownThreshold = 3,
    this.cooldownDuration = const Duration(seconds: 10),
    this.maxCooldownDuration = const Duration(seconds: 60),
    this.successStreakForIncrease = 2,
    int Function()? clockMillis,
  })  : assert(minConcurrency >= 1),
        assert(maxConcurrency >= minConcurrency),
        assert(failureCooldownThreshold >= 1),
        assert(successStreakForIncrease >= 1),
        initialConcurrency =
            initialConcurrency.clamp(minConcurrency, maxConcurrency),
        _clockMillis =
            clockMillis ?? (() => DateTime.now().millisecondsSinceEpoch);

  PeerConcurrencyState _getState(String peerId) {
    return _peerStates.putIfAbsent(
      peerId,
      () => PeerConcurrencyState(
        peerId: peerId,
        allowedConcurrency: initialConcurrency,
      ),
    );
  }

  /// Returns true if a new chunk request can be assigned to [peerId].
  bool canRequestFrom(String peerId) {
    final state = _getState(peerId);
    final now = _clockMillis();

    if (now < state.cooldownUntilMillis) {
      return false; // In cooldown period
    }

    return state.inFlightCount < state.allowedConcurrency;
  }

  /// Returns `true` when [peerId] is currently in a cooldown window.
  bool isInCooldown(String peerId) {
    return _clockMillis() < _getState(peerId).cooldownUntilMillis;
  }

  /// Remaining cooldown duration for [peerId], or [Duration.zero].
  Duration remainingCooldown(String peerId) {
    final remaining = _getState(peerId).cooldownUntilMillis - _clockMillis();
    return remaining > 0 ? Duration(milliseconds: remaining) : Duration.zero;
  }

  /// Filters candidate peers to only those with capacity and not in cooldown.
  List<PeerInfo> filterAvailableCandidates(List<PeerInfo> peers) {
    return peers.where((p) {
      if (p.connectionStatus == 'disconnected') return false;
      return canRequestFrom(p.peerId);
    }).toList();
  }

  /// Marks a chunk download in flight.
  void markRequestStarted(String peerId) {
    final state = _getState(peerId);
    state.inFlightCount++;
  }

  /// Handles successful chunk delivery: resets failure/cooldown streaks and
  /// applies Additive Increase after [successStreakForIncrease] successes.
  void markRequestSuccess(String peerId) {
    final state = _getState(peerId);
    state.inFlightCount = max(0, state.inFlightCount - 1);
    state.consecutiveFailures = 0;
    state.cooldownCount = 0;
    state.successStreak++;

    if (state.successStreak >= successStreakForIncrease) {
      state.allowedConcurrency =
          min(maxConcurrency, state.allowedConcurrency + 1);
      state.successStreak = 0;
    }
  }

  /// Handles a chunk request failure according to its transport semantics.
  ///
  /// - **Congestion signals** (`timeout*`, `httpError`, `connectionRefused`,
  ///   `unknown`, or omitted reason): multiplicative decrease (`~/ 2`) and
  ///   failure-streak tracking toward bounded exponential cooldown.
  /// - **Integrity failures** (`sha256Mismatch`, `lengthMismatch`): do NOT
  ///   halve link concurrency, but increment the peer failure streak so
  ///   repeatedly corrupt peers enter cooldown.
  /// - **Missing chunk (`notFound`)**: release in-flight slot and record
  ///   `nonCongestionFailures`; do NOT halve concurrency or trigger cooldown.
  /// - **Local / lifecycle reasons** (`cancelled`, `diskWriteFailure`,
  ///   `diskSpaceInsufficient`, `retriesExhausted`): release in-flight slot
  ///   only without penalizing the peer.
  void markRequestFailure(
    String peerId, {
    TransferFailureReason? failureReason,
  }) {
    final state = _getState(peerId);
    state.inFlightCount = max(0, state.inFlightCount - 1);

    switch (failureReason) {
      case TransferFailureReason.cancelled:
      case TransferFailureReason.diskWriteFailure:
      case TransferFailureReason.diskSpaceInsufficient:
      case TransferFailureReason.retriesExhausted:
        return;

      case TransferFailureReason.notFound:
        state.nonCongestionFailures++;
        return;

      case TransferFailureReason.sha256Mismatch:
      case TransferFailureReason.lengthMismatch:
        state.nonCongestionFailures++;
        state.successStreak = 0;
        _recordFailureAndMaybeCooldown(state);
        return;

      case TransferFailureReason.connectionRefused:
      case TransferFailureReason.timeoutConnection:
      case TransferFailureReason.timeoutHeaders:
      case TransferFailureReason.timeoutBody:
      case TransferFailureReason.httpError:
      case TransferFailureReason.unknown:
      case null:
        state.successStreak = 0;
        state.allowedConcurrency =
            max(minConcurrency, state.allowedConcurrency ~/ 2);
        _recordFailureAndMaybeCooldown(state);
        return;
    }
  }

  void _recordFailureAndMaybeCooldown(PeerConcurrencyState state) {
    state.consecutiveFailures++;
    if (state.consecutiveFailures >= failureCooldownThreshold) {
      final multiplier = 1 << state.cooldownCount.clamp(0, 6);
      final scaledMillis = cooldownDuration.inMilliseconds * multiplier;
      final cappedMillis =
          min(maxCooldownDuration.inMilliseconds, scaledMillis);
      state.cooldownUntilMillis = _clockMillis() + cappedMillis;
      state.cooldownCount++;
      state.consecutiveFailures = 0;
    }
  }

  int getAllowedConcurrency(String peerId) =>
      _getState(peerId).allowedConcurrency;
  int getInFlightCount(String peerId) => _getState(peerId).inFlightCount;
  int getConsecutiveFailures(String peerId) =>
      _getState(peerId).consecutiveFailures;
  int getNonCongestionFailures(String peerId) =>
      _getState(peerId).nonCongestionFailures;
  int getCooldownCount(String peerId) => _getState(peerId).cooldownCount;

  void reset() {
    _peerStates.clear();
  }
}
