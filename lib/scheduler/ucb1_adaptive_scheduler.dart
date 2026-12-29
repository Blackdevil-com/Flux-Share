import 'dart:math';
import '../models/peer.dart';
import 'chunk_scheduler.dart';

/// Semantic classification of chunk transfer failures so the scheduler does not
/// treat every error identically as network congestion.
enum TransferFailureKind {
  timeout,
  connectionFailure,
  peerDisconnected,
  missingChunk,
  hashMismatch,
  unknown,
}

class PeerUCBStats {
  final String peerId;
  int observations = 0;
  double cumulativeReward = 0.0;
  double effectiveObservations = 0.0;
  double discountedRewardSum = 0.0;
  double lastRecordedThroughput = 0.0;
  double emaThroughputMbPerSec = 0.0;
  int totalFailures = 0;
  int consecutiveFailures = 0;
  TransferFailureKind? lastFailureKind;

  PeerUCBStats(this.peerId);

  /// Discounted mean reward for non-stationary adaptation. Falls back to the
  /// classic cumulative mean if discounted observations are effectively zero.
  double get meanReward {
    if (effectiveObservations > 1e-6) {
      return discountedRewardSum / effectiveObservations;
    }
    return observations > 0 ? (cumulativeReward / observations) : 0.0;
  }
}

/// Multi-Armed Bandit (MAB) chunk scheduler implementing Discounted-UCB1:
/// `UCB(peer) = discountedMeanReward(peer) + c * sqrt(ln(N_eff) / n_eff(peer))`
///
/// Key properties:
/// - Authoritative exploration constant: `c = sqrt(2) ≈ 1.41421356`
///   (Auer et al., 2002, matching `[0, 1]` reward bounds).
/// - Non-stationary adaptation via global exponential discounting
///   (`discountFactor`, default `0.9`) so stale observations gradually decay
///   and recovering or degrading peers are detected smoothly.
/// - Adaptive throughput reward normalization (with `1.0 MB/s` floor) so slow
///   networks retain meaningful reward separation and fast networks (>40 MB/s)
///   are not artificially compressed at the ceiling.
/// - Differentiated, recoverable failure penalties based on failure semantics
///   (timeout, connection failure, disconnect, missing chunk, hash mismatch).
class UCB1AdaptiveScheduler implements ChunkScheduler {
  /// Authoritative default exploration constant (`sqrt(2)`).
  static const double defaultExplorationConstant = 1.41421356;

  /// Fallback normalization ceiling when adaptive normalization is disabled.
  static const double defaultReferenceThroughputMbPerSec = 40.0;

  /// Minimum normalization floor (MB/s) so near-zero noise does not inflate
  /// rewards to 1.0 on very slow links.
  static const double minAdaptiveThroughputFloorMbPerSec = 1.0;

  final double explorationConstant;
  final double referenceThroughputMbPerSec;
  final double failurePenalty;
  final double discountFactor;
  final bool useAdaptiveNormalization;
  final double throughputEmaAlpha;

  final Map<String, PeerUCBStats> _stats = {};
  int _totalObservations = 0;
  double _effectiveTotalObservations = 0.0;
  double _observedPeakThroughputMbPerSec = 0.0;

  UCB1AdaptiveScheduler({
    this.explorationConstant = defaultExplorationConstant,
    this.referenceThroughputMbPerSec = defaultReferenceThroughputMbPerSec,
    this.failurePenalty = 0.0,
    this.discountFactor = 0.9,
    this.useAdaptiveNormalization = true,
    this.throughputEmaAlpha = 0.3,
  })  : assert(discountFactor > 0.0 && discountFactor <= 1.0),
        assert(referenceThroughputMbPerSec > 0.0),
        assert(throughputEmaAlpha > 0.0 && throughputEmaAlpha <= 1.0);

  int get totalObservations => _totalObservations;
  double get effectiveTotalObservations => _effectiveTotalObservations;
  double get observedPeakThroughputMbPerSec => _observedPeakThroughputMbPerSec;
  Map<String, PeerUCBStats> get peerStats => Map.unmodifiable(_stats);

  PeerUCBStats _getStats(String peerId) {
    return _stats.putIfAbsent(peerId, () => PeerUCBStats(peerId));
  }

  /// Classifies a failure reason string into a semantic [TransferFailureKind].
  static TransferFailureKind classifyFailure(String? errorMessage) {
    final msg = errorMessage?.trim().toLowerCase() ?? '';
    if (msg.isEmpty) return TransferFailureKind.unknown;
    if (msg.contains('hash') ||
        msg.contains('sha-256') ||
        msg.contains('sha256') ||
        msg.contains('checksum') ||
        msg.contains('integrity') ||
        msg.contains('mismatch') ||
        msg.contains('corrupt')) {
      return TransferFailureKind.hashMismatch;
    }
    if (msg.contains('disconnect') ||
        msg.contains('offline') ||
        msg.contains('closed')) {
      return TransferFailureKind.peerDisconnected;
    }
    if (msg.contains('404') ||
        msg.contains('not found') ||
        msg.contains('missing chunk') ||
        msg.contains('unavailable')) {
      return TransferFailureKind.missingChunk;
    }
    if (msg.contains('timeout') || msg.contains('timed out')) {
      return TransferFailureKind.timeout;
    }
    if (msg.contains('connection') ||
        msg.contains('socket') ||
        msg.contains('refused') ||
        msg.contains('reset') ||
        msg.contains('unreachable') ||
        msg.contains('network')) {
      return TransferFailureKind.connectionFailure;
    }
    return TransferFailureKind.unknown;
  }

  /// Maps a semantic failure kind to a bounded penalty reward.
  ///
  /// Missing chunks receive a light penalty (they indicate chunk availability,
  /// not link congestion). Hash mismatches receive the strongest penalty.
  double penaltyForFailure(TransferFailureKind kind) {
    switch (kind) {
      case TransferFailureKind.missingChunk:
        return -0.10;
      case TransferFailureKind.timeout:
        return failurePenalty < 0.0 ? failurePenalty : -0.15;
      case TransferFailureKind.connectionFailure:
        return -0.25;
      case TransferFailureKind.peerDisconnected:
        return -0.35;
      case TransferFailureKind.hashMismatch:
        return -0.50;
      case TransferFailureKind.unknown:
        return failurePenalty;
    }
  }

  /// Current throughput normalization ceiling (MB/s).
  double get effectiveNormalizationCeilingMbPerSec {
    if (!useAdaptiveNormalization) {
      return referenceThroughputMbPerSec;
    }
    return max(
      minAdaptiveThroughputFloorMbPerSec,
      _observedPeakThroughputMbPerSec,
    );
  }

  /// Calculates the Discounted-UCB1 score for a candidate peer.
  double calculateUCBScore(String peerId) {
    final s = _getStats(peerId);
    if (s.observations == 0) {
      return double.infinity; // Guarantee initial trial for unseen peers
    }
    final nEff = max(s.effectiveObservations, 1e-6);
    final totalEff = max(_effectiveTotalObservations, 1.0);

    final exploitation = s.meanReward;
    final exploration =
        explorationConstant * sqrt(max(0.0, log(totalEff)) / nEff);
    final score = exploitation + exploration;
    return score.isNaN ? exploitation : score;
  }

  void _applyGlobalDiscount() {
    if (discountFactor >= 1.0) return;
    _effectiveTotalObservations *= discountFactor;
    for (final stat in _stats.values) {
      stat.effectiveObservations *= discountFactor;
      stat.discountedRewardSum *= discountFactor;
    }
    // Slowly relax observed peak so the reward scale adapts downward when
    // overall network conditions degrade.
    if (useAdaptiveNormalization && _observedPeakThroughputMbPerSec > 0.0) {
      _observedPeakThroughputMbPerSec = max(
        minAdaptiveThroughputFloorMbPerSec,
        _observedPeakThroughputMbPerSec * (0.98 + 0.02 * discountFactor),
      );
    }
  }

  @override
  PeerInfo? selectSource(Set<int> missingChunks, List<PeerInfo> candidates) {
    if (missingChunks.isEmpty || candidates.isEmpty) return null;

    final eligible = candidates.where((p) {
      if (p.connectionStatus == 'disconnected') return false;
      return p.availableChunks.any((c) => missingChunks.contains(c));
    }).toList();

    if (eligible.isEmpty) return null;

    PeerInfo? bestPeer;
    double bestScore = -double.infinity;

    for (final peer in eligible) {
      final score = calculateUCBScore(peer.peerId);
      if (score > bestScore) {
        bestScore = score;
        bestPeer = peer;
      }
    }

    return bestPeer;
  }

  @override
  ScheduledChunk? schedule({
    required Set<int> missingChunks,
    required List<PeerInfo> candidates,
    String? coordinatorPeerId,
  }) {
    if (missingChunks.isEmpty || candidates.isEmpty) return null;

    final eligible = candidates.where((p) {
      if (p.connectionStatus == 'disconnected') return false;
      return p.availableChunks.any((c) => missingChunks.contains(c)) ||
          p.peerId == coordinatorPeerId;
    }).toList();

    if (eligible.isEmpty) return null;

    PeerInfo? bestPeer;
    double bestScore = -double.infinity;

    for (final peer in eligible) {
      final score = calculateUCBScore(peer.peerId);
      if (score > bestScore) {
        bestScore = score;
        bestPeer = peer;
      }
    }

    final selectedPeer = bestPeer;
    if (selectedPeer == null) return null;

    final targetChunkId = missingChunks.firstWhere(
      (id) =>
          selectedPeer.availableChunks.contains(id) ||
          selectedPeer.peerId == coordinatorPeerId,
      orElse: () => missingChunks.first,
    );

    return ScheduledChunk(chunkId: targetChunkId, peer: selectedPeer);
  }

  @override
  void recordTransferResult({
    required String peerId,
    required int chunkId,
    required bool success,
    required int bytesTransferred,
    required Duration duration,
    String? errorMessage,
  }) {
    _applyGlobalDiscount();

    final s = _getStats(peerId);
    _totalObservations++;
    _effectiveTotalObservations += 1.0;
    s.observations++;
    s.effectiveObservations += 1.0;

    if (!success) {
      final kind = classifyFailure(errorMessage);
      final penalty = penaltyForFailure(kind);
      s.totalFailures++;
      s.consecutiveFailures++;
      s.lastFailureKind = kind;
      s.cumulativeReward += penalty;
      s.discountedRewardSum += penalty;
      return;
    }

    s.consecutiveFailures = 0;

    final seconds = duration.inMicroseconds / 1000000.0;
    if (seconds <= 0 || bytesTransferred <= 0) {
      // Invalid sample; treat conservatively without corrupting throughput EMA.
      s.cumulativeReward += 0.1;
      s.discountedRewardSum += 0.1;
      return;
    }

    final speedMbPerSec = (bytesTransferred / (1024 * 1024)) / seconds;
    if (!speedMbPerSec.isFinite || speedMbPerSec < 0.0) {
      s.cumulativeReward += 0.1;
      s.discountedRewardSum += 0.1;
      return;
    }

    s.lastRecordedThroughput = speedMbPerSec;
    if (s.emaThroughputMbPerSec <= 0.0) {
      s.emaThroughputMbPerSec = speedMbPerSec;
    } else {
      s.emaThroughputMbPerSec = throughputEmaAlpha * speedMbPerSec +
          (1.0 - throughputEmaAlpha) * s.emaThroughputMbPerSec;
    }

    if (useAdaptiveNormalization &&
        speedMbPerSec > _observedPeakThroughputMbPerSec) {
      _observedPeakThroughputMbPerSec = speedMbPerSec;
    }

    final ceiling = effectiveNormalizationCeilingMbPerSec;
    final normalized = (speedMbPerSec / ceiling).clamp(0.0, 1.0);
    s.cumulativeReward += normalized;
    s.discountedRewardSum += normalized;
  }

  void reset() {
    _stats.clear();
    _totalObservations = 0;
    _effectiveTotalObservations = 0.0;
    _observedPeakThroughputMbPerSec = 0.0;
  }
}
