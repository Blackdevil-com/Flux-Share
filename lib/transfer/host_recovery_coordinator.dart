import '../models/peer.dart';

/// Snapshot assessment of whether a transfer can recover from surviving peers
/// after the original host disconnects.
class RecoveryAssessment {
  final bool canRecover;
  final String? electedCoordinatorPeerId;
  final Set<int> recoverableChunks;
  final Set<int> unrecoverableChunks;
  final List<PeerInfo> survivingPeers;

  const RecoveryAssessment({
    required this.canRecover,
    required this.electedCoordinatorPeerId,
    required this.recoverableChunks,
    required this.unrecoverableChunks,
    required this.survivingPeers,
  });
}

/// Deterministic host-disconnection detector and recovery coordinator.
///
/// Design:
/// - Distinguishes transient host errors from confirmed host loss using
///   [hostLossThreshold] consecutive failures (default `3`).
/// - Avoids split-brain by electing a single deterministic recovery coordinator
///   among surviving connected peers: highest verified chunk count for the file,
///   tie-broken by lexicographically smallest `peerId`.
/// - Explicitly reports `unrecoverableChunks` when no surviving peer owns a
///   required chunk so callers never falsely mark an incomplete file complete.
class HostRecoveryCoordinator {
  final String originalCoordinatorPeerId;
  final int hostLossThreshold;
  final int maxRecoveryAttempts;

  int _consecutiveHostFailures = 0;
  int _recoveryAttempts = 0;
  bool _hostConfirmedLost = false;
  String? _activeCoordinatorPeerId;

  HostRecoveryCoordinator({
    required this.originalCoordinatorPeerId,
    this.hostLossThreshold = 3,
    this.maxRecoveryAttempts = 5,
  })  : assert(hostLossThreshold >= 1),
        assert(maxRecoveryAttempts >= 1),
        _activeCoordinatorPeerId = originalCoordinatorPeerId;

  bool get isHostLost => _hostConfirmedLost;
  int get consecutiveHostFailures => _consecutiveHostFailures;
  int get recoveryAttempts => _recoveryAttempts;
  String? get activeCoordinatorPeerId => _activeCoordinatorPeerId;
  bool get hasExhaustedRecoveryAttempts =>
      _recoveryAttempts >= maxRecoveryAttempts;

  /// Records a transient failure reaching the original coordinator.
  /// Returns `true` when the failure threshold confirms host loss.
  bool recordHostFailure() {
    _consecutiveHostFailures++;
    if (_consecutiveHostFailures >= hostLossThreshold) {
      _hostConfirmedLost = true;
    }
    return _hostConfirmedLost;
  }

  /// Explicitly marks the original coordinator as disconnected (e.g. fatal
  /// disconnect or WS closure verified beyond transient retry).
  void markHostDisconnected() {
    _hostConfirmedLost = true;
  }

  /// Records a successful contact with the original coordinator, clearing
  /// transient failure state.
  void recordHostHealthy() {
    _consecutiveHostFailures = 0;
    _hostConfirmedLost = false;
    _activeCoordinatorPeerId = originalCoordinatorPeerId;
  }

  /// Evaluates whether [missingChunks] can be recovered from [candidates] for
  /// [fileId], and deterministically elects a single recovery coordinator among
  /// surviving connected peers (including [localPeerId] if supplied).
  RecoveryAssessment assessRecoverability({
    required String fileId,
    required Set<int> missingChunks,
    required List<PeerInfo> candidates,
    String? localPeerId,
    Set<int> localVerifiedChunks = const {},
  }) {
    final surviving = candidates
        .where((p) =>
            p.connectionStatus != 'disconnected' &&
            p.peerId != originalCoordinatorPeerId)
        .toList();

    final availableUnion = <int>{};
    for (final peer in surviving) {
      final chunks = _chunksForFile(peer, fileId);
      availableUnion.addAll(chunks);
    }

    final recoverable = missingChunks.intersection(availableUnion);
    final unrecoverable = missingChunks.difference(availableUnion);
    final canRecover = unrecoverable.isEmpty;

    final elected = _electCoordinator(
      fileId: fileId,
      survivingPeers: surviving,
      localPeerId: localPeerId,
      localVerifiedChunks: localVerifiedChunks,
    );

    return RecoveryAssessment(
      canRecover: canRecover,
      electedCoordinatorPeerId: elected,
      recoverableChunks: recoverable,
      unrecoverableChunks: unrecoverable,
      survivingPeers: surviving,
    );
  }

  /// Transitions recovery coordination using [assessment]. Returns `false` if
  /// recovery is impossible or recovery attempts are exhausted.
  bool beginRecovery(RecoveryAssessment assessment) {
    if (!assessment.canRecover || hasExhaustedRecoveryAttempts) {
      return false;
    }
    _recoveryAttempts++;
    if (assessment.electedCoordinatorPeerId != null) {
      _activeCoordinatorPeerId = assessment.electedCoordinatorPeerId;
    }
    return true;
  }

  Set<int> _chunksForFile(PeerInfo peer, String fileId) {
    final perFile = peer.availableChunksByFile[fileId];
    if (perFile != null && perFile.isNotEmpty) return perFile;
    return peer.availableChunks;
  }

  /// Deterministic election: peer with the most verified chunks wins; ties are
  /// broken by lexicographically smallest `peerId`.
  String? _electCoordinator({
    required String fileId,
    required List<PeerInfo> survivingPeers,
    String? localPeerId,
    Set<int> localVerifiedChunks = const {},
  }) {
    final scores = <String, int>{};
    for (final peer in survivingPeers) {
      scores[peer.peerId] = _chunksForFile(peer, fileId).length;
    }
    if (localPeerId != null && localPeerId.isNotEmpty) {
      scores[localPeerId] = localVerifiedChunks.length;
    }
    if (scores.isEmpty) return null;

    String? winner;
    int bestCount = -1;
    for (final entry in scores.entries) {
      if (entry.value > bestCount ||
          (entry.value == bestCount &&
              (winner == null || entry.key.compareTo(winner) < 0))) {
        bestCount = entry.value;
        winner = entry.key;
      }
    }
    return winner;
  }
}
