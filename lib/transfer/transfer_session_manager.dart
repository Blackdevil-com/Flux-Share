import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import '../models/connected_receiver.dart';
import '../models/batch_manifest.dart';
import '../models/device.dart';
import '../models/file_info.dart';
import '../models/manifest.dart';
import '../models/transfer.dart';
import '../network/local_server.dart';
import '../protocol/protocol_constants.dart';
import '../services/background_transfer_service.dart';
import '../services/managed_temporary_file_service.dart';
import 'batch_transfer_coordinator.dart';
import 'transfer_engine.dart';
import '../discovery/discovery_service.dart';
import '../room/room_manager.dart';

/// Represents an authoritative point-in-time snapshot of the active transfer session.
class TransferProgressSnapshot {
  final String sessionId;
  final bool isHost;
  final TransferStatus status;
  final double progressPercent;
  final double speedMbPerSec;
  final int bytesTransferred;
  final int totalBytes;
  final int remainingSeconds;
  final int completedFiles;
  final int totalFiles;
  final String currentFileName;
  final List<BatchTransferItem> items;
  final Map<String, double> receiverProgressMap;
  final Map<String, int> peerChunkContributions;
  final List<ConnectedReceiver> connectedReceivers;
  final String? errorMessage;
  final bool isPreviewReady;
  final int elapsedSeconds;
  final double averageSpeedMbPerSec;
  final String? schedulerMode;

  const TransferProgressSnapshot({
    required this.sessionId,
    required this.isHost,
    required this.status,
    required this.progressPercent,
    required this.speedMbPerSec,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.remainingSeconds,
    this.completedFiles = 0,
    this.totalFiles = 1,
    this.currentFileName = '',
    this.items = const [],
    this.receiverProgressMap = const {},
    this.peerChunkContributions = const {},
    this.connectedReceivers = const [],
    this.errorMessage,
    this.isPreviewReady = false,
    this.elapsedSeconds = 0,
    this.averageSpeedMbPerSec = 0.0,
    this.schedulerMode,
  });

  bool get isCompleted => status == TransferStatus.completed;
  bool get isPaused => status == TransferStatus.paused;
  bool get isCancelled => status == TransferStatus.cancelled;
  bool get isFailed => status == TransferStatus.failed;
  bool get isTransferring => status == TransferStatus.transferring;
  int get activeReceiverCount => connectedReceivers
      .where((r) =>
          r.status != ReceiverStatus.disconnected &&
          r.status != ReceiverStatus.failed)
      .length;

  /// Formats a duration in seconds as `MM:SS` (or `H:MM:SS` for >= 1 hour).
  static String formatDurationSeconds(int seconds) {
    final safeSeconds = seconds < 0 ? 0 : seconds;
    final hours = safeSeconds ~/ 3600;
    final mins = ((safeSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final secs = (safeSeconds % 60).toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$mins:$secs';
    }
    return '$mins:$secs';
  }

  /// Computes average throughput in MB/s guarded against zero-duration division.
  static double computeAverageSpeedMbPerSec({
    required int totalBytes,
    required Duration elapsed,
    double fallbackSpeedMbPerSec = 0.0,
  }) {
    if (totalBytes <= 0) return 0.0;
    final elapsedUs = elapsed.inMicroseconds;
    if (elapsedUs <= 0) {
      return fallbackSpeedMbPerSec.isFinite && fallbackSpeedMbPerSec > 0.0
          ? fallbackSpeedMbPerSec
          : 0.0;
    }
    final speed = (totalBytes / (1024 * 1024)) / (elapsedUs / 1000000.0);
    if (!speed.isFinite || speed < 0.0) {
      return fallbackSpeedMbPerSec.isFinite && fallbackSpeedMbPerSec > 0.0
          ? fallbackSpeedMbPerSec
          : 0.0;
    }
    return speed;
  }

  String get formattedDuration => formatDurationSeconds(elapsedSeconds);

  String get formattedAverageSpeed {
    final safeSpeed = averageSpeedMbPerSec.isFinite && averageSpeedMbPerSec > 0
        ? averageSpeedMbPerSec
        : (speedMbPerSec.isFinite && speedMbPerSec > 0 ? speedMbPerSec : 0.0);
    if (safeSpeed > 0.0) {
      return '${safeSpeed.toStringAsFixed(2)} MB/s';
    }
    return '0.00 MB/s';
  }

  String get formattedRemainingTime {
    if (isPaused) return 'Paused';
    if (progressPercent >= 100.0) return '00:00';
    if (speedMbPerSec <= 0.05 && remainingSeconds <= 0) return '--:--';
    final mins = (remainingSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (remainingSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }
}

/// Decoupled, lifecycle-independent coordinator that manages active transfers.
/// Keeps transfers active when the Flutter UI is disposed, screen turns off,
/// or user navigates between screens. Bridges to Android foreground service.
class TransferSessionManager {
  static final TransferSessionManager _instance =
      TransferSessionManager._internal();

  factory TransferSessionManager() => _instance;
  static TransferSessionManager get instance => _instance;

  final StreamController<TransferProgressSnapshot> _progressController =
      StreamController<TransferProgressSnapshot>.broadcast();

  TransferProgressSnapshot? _currentSnapshot;
  BatchTransferCoordinator? _activeCoordinator;
  TransferEngine? _activeSingleEngine;
  LocalServer? _activeServer;
  StreamSubscription? _activeSub;

  final Map<String, double> _hostReceiverProgress = {};
  final Map<String, int> _hostReceiverBytes = {};
  final Map<String, double> _hostReceiverSpeed = {};
  final Map<String, Set<String>> _hostReceiverCompletedFiles = {};
  final Map<String, int> _hostReceiverCompletedCount = {};
  StreamSubscription? _serverReceiversSub;
  List<Device> _activeReceivers = [];
  FileInfo? _activeFileInfo;
  BatchManifest? _activeBatchManifest;
  Manifest? _activeManifest;
  String? _roomPin;
  String? _activeSessionId;
  bool _isHost = false;
  bool _isPaused = false;
  bool _hostCompletedEmitted = false;
  bool get isPaused => _isPaused;
  double _displayedProgressPercent = 0.0;
  double _lastEffectiveSpeed = 0.0;
  DateTime? _lastHostSnapshotTime;
  int _lastHostBytesTransferred = 0;
  DateTime? _sessionStartedAt;
  DateTime? _pausedAt;
  Duration _totalPausedDuration = Duration.zero;
  DateTime? _sessionCompletedAt;
  Duration? _confirmedReceiverDuration;
  double? _confirmedReceiverAverageSpeed;
  String? _confirmedSchedulerMode;
  final Stopwatch _activeStopwatch = Stopwatch();

  Duration _activeElapsedDuration([DateTime? now]) {
    if (_activeStopwatch.isRunning || _activeStopwatch.elapsedMicroseconds > 0) {
      return _activeStopwatch.elapsed;
    }
    final started = _sessionStartedAt;
    if (started == null) return Duration.zero;
    final end = _sessionCompletedAt ?? _pausedAt ?? (now ?? DateTime.now());
    final raw = end.difference(started) - _totalPausedDuration;
    return raw.isNegative ? Duration.zero : raw;
  }

  TransferSessionManager._internal() {
    BackgroundTransferService.instance.addCancelListener(() {
      debugPrint('[TransferSessionManager] Notification cancel triggered');
      cancel();
    });
  }

  Stream<TransferProgressSnapshot> get progressStream =>
      _progressController.stream;
  TransferProgressSnapshot? get currentSnapshot => _currentSnapshot;
  bool get hasActiveSession =>
      _currentSnapshot != null &&
      !_currentSnapshot!.isCompleted &&
      !_currentSnapshot!.isCancelled &&
      !_currentSnapshot!.isFailed;

  bool get isHost => _isHost;
  List<Device> get activeReceivers => List.unmodifiable(_activeReceivers);
  FileInfo? get activeFileInfo => _activeFileInfo;
  BatchManifest? get activeBatchManifest => _activeBatchManifest;
  Manifest? get activeManifest => _activeManifest;
  String? get roomPin => _roomPin;
  BatchTransferCoordinator? get activeCoordinator => _activeCoordinator;
  TransferEngine? get activeSingleEngine => _activeSingleEngine;

  /// Starts a host (sender) transfer session.
  Future<void> startHostSession({
    required LocalServer server,
    required BatchManifest batchManifest,
    required List<Device> receivers,
    required String? roomPin,
    String? sessionId,
  }) async {
    _cleanExistingSession();

    _isHost = true;
    _isPaused = false;
    _hostCompletedEmitted = false;
    _activeSessionId = sessionId ?? batchManifest.batchId;
    _activeServer = server;
    _activeBatchManifest = batchManifest;
    _activeReceivers = receivers;
    _roomPin = roomPin;
    _activeFileInfo = batchManifest.manifests.isNotEmpty
        ? FileInfo(
            id: batchManifest.manifests.first.fileId,
            name: batchManifest.manifests.first.fileName,
            sizeBytes: batchManifest.manifests.first.fileSize,
            formattedSize: batchManifest.formattedTotalSize,
            extension: batchManifest.manifests.first.fileName.split('.').last,
            type: FileType.Other,
          )
        : null;

    _hostReceiverProgress.clear();
    _hostReceiverBytes.clear();
    _hostReceiverSpeed.clear();
    _hostReceiverCompletedFiles.clear();
    _hostReceiverCompletedCount.clear();
    _lastHostSnapshotTime = null;
    _lastHostBytesTransferred = 0;
    _lastEffectiveSpeed = 0.0;
    _displayedProgressPercent = 0.0;
    _sessionStartedAt = DateTime.now();
    _pausedAt = null;
    _totalPausedDuration = Duration.zero;
    _sessionCompletedAt = null;
    _confirmedReceiverDuration = null;
    _confirmedReceiverAverageSpeed = null;
    _confirmedSchedulerMode = null;
    _activeStopwatch
      ..reset()
      ..start();
    for (final r in receivers) {
      _hostReceiverProgress[r.id] = 0.0;
      _hostReceiverBytes[r.id] = 0;
    }
    // Always start every receiver at 0% / 0 bytes for a NEW host batch session.
    // Never inherit stale progressPercent (e.g. 100.0% from a prior transfer)
    // from LocalServer.connectedReceivers — doing so caused immediate false
    // "Transfer Complete" and premature clearBatch() -> HTTP 404: No active batch.
    for (final cr in server.connectedReceivers) {
      _hostReceiverProgress[cr.peerId] = 0.0;
      _hostReceiverBytes[cr.peerId] = 0;
    }

    _activeServer!.addControlListener(_handleHostControlMessage);
    _serverReceiversSub =
        _activeServer!.connectedReceiversStream.listen((list) {
      final totalB = _activeBatchManifest?.totalBytes ?? 0;
      for (final cr in list) {
        if (_activeServer?.enableServedBytesAsProgressFallback == true) {
          final currentP = _hostReceiverProgress[cr.peerId] ?? 0.0;
          final currentB = _hostReceiverBytes[cr.peerId] ?? 0;
          final clampedP = cr.progressPercent.clamp(0.0, 100.0);
          final clampedB = totalB > 0
              ? cr.bytesReceived.clamp(0, totalB)
              : max(0, cr.bytesReceived);

          _hostReceiverProgress[cr.peerId] = max(currentP, clampedP);
          _hostReceiverBytes[cr.peerId] = max(currentB, clampedB);
        } else {
          // In confirmed-progress mode, ensure the receiver exists in progress tracking,
          // but do not let server-served bytes override receiver-committed progress.
          _hostReceiverProgress.putIfAbsent(cr.peerId, () => 0.0);
          _hostReceiverBytes.putIfAbsent(cr.peerId, () => 0);
        }
      }
      _updateHostSnapshot();
    });

    final totalFiles = batchManifest.totalFiles;
    final totalBytes = batchManifest.totalBytes;

    _currentSnapshot = TransferProgressSnapshot(
      sessionId: batchManifest.batchId,
      isHost: true,
      status: TransferStatus.transferring,
      progressPercent: 0.0,
      speedMbPerSec: 0.0,
      bytesTransferred: 0,
      totalBytes: totalBytes,
      remainingSeconds: 0,
      completedFiles: 0,
      totalFiles: totalFiles,
      currentFileName: batchManifest.manifests.first.fileName,
      receiverProgressMap: Map.from(_hostReceiverProgress),
      connectedReceivers: server.connectedReceivers,
    );
    _emitSnapshot();

    await BackgroundTransferService.instance.startForeground(
      title: 'FluxShare — Hosting $totalFiles file${totalFiles > 1 ? 's' : ''}',
      message: 'Waiting for receivers to download...',
      progress: 0,
      maxProgress: 100,
    );
  }

  /// Starts a receiver transfer session with a BatchTransferCoordinator.
  Future<void> startReceiverBatchSession({
    required BatchTransferCoordinator coordinator,
    required BatchManifest batchManifest,
  }) async {
    _cleanExistingSession();

    _isHost = false;
    _isPaused = false;
    _sessionStartedAt = DateTime.now();
    _pausedAt = null;
    _totalPausedDuration = Duration.zero;
    _sessionCompletedAt = null;
    _confirmedReceiverDuration = null;
    _confirmedReceiverAverageSpeed = null;
    _confirmedSchedulerMode = null;
    _activeStopwatch
      ..reset()
      ..start();
    _activeCoordinator = coordinator;
    _activeBatchManifest = batchManifest;
    _activeFileInfo =
        coordinator.items.isNotEmpty ? coordinator.items.first.fileInfo : null;

    final totalFiles = coordinator.items.length;
    final totalBytes = coordinator.totalBytes;

    _currentSnapshot = TransferProgressSnapshot(
      sessionId: coordinator.batchId,
      isHost: false,
      status: TransferStatus.transferring,
      progressPercent: 0.0,
      speedMbPerSec: 0.0,
      bytesTransferred: 0,
      totalBytes: totalBytes,
      remainingSeconds: 0,
      completedFiles: 0,
      totalFiles: totalFiles,
      currentFileName: coordinator.items.isNotEmpty
          ? coordinator.items.first.fileInfo.name
          : '',
      items: coordinator.items,
    );
    _emitSnapshot();

    await BackgroundTransferService.instance.startForeground(
      title:
          'FluxShare — Receiving $totalFiles file${totalFiles > 1 ? 's' : ''}',
      message: 'Starting parallel download...',
      progress: 0,
      maxProgress: 100,
    );

    _activeSub = coordinator.progressStream.listen(_handleBatchEvent);
  }

  /// Starts a receiver single-engine transfer session.
  Future<void> startReceiverSingleSession({
    required TransferEngine engine,
    required Manifest manifest,
    required FileInfo fileInfo,
  }) async {
    _cleanExistingSession();

    _isHost = false;
    _isPaused = false;
    _sessionStartedAt = DateTime.now();
    _pausedAt = null;
    _totalPausedDuration = Duration.zero;
    _sessionCompletedAt = null;
    _confirmedReceiverDuration = null;
    _confirmedReceiverAverageSpeed = null;
    _confirmedSchedulerMode = null;
    _activeStopwatch
      ..reset()
      ..start();
    _activeSingleEngine = engine;
    _activeManifest = manifest;
    _activeFileInfo = fileInfo;

    _currentSnapshot = TransferProgressSnapshot(
      sessionId: manifest.fileId,
      isHost: false,
      status: TransferStatus.transferring,
      progressPercent: 0.0,
      speedMbPerSec: 0.0,
      bytesTransferred: 0,
      totalBytes: manifest.fileSize,
      remainingSeconds: 0,
      completedFiles: 0,
      totalFiles: 1,
      currentFileName: manifest.fileName,
    );
    _emitSnapshot();

    await BackgroundTransferService.instance.startForeground(
      title: 'FluxShare — Receiving ${manifest.fileName}',
      message: 'Starting download...',
      progress: 0,
      maxProgress: 100,
    );

    _activeSub = engine.progressStream.listen(_handleSingleEngineEvent);
  }

  void _handleBatchEvent(BatchProgressEvent event) {
    final activeItem = event.items.firstWhere(
      (i) => i.status == TransferStatus.transferring,
      orElse: () =>
          event.items.isNotEmpty ? event.items.last : event.items.first,
    );

    final status = event.isCompleted
        ? TransferStatus.completed
        : event.isCancelled
            ? TransferStatus.cancelled
            : event.isPaused
                ? TransferStatus.paused
                : TransferStatus.transferring;

    // Aggregate peer contributions across items
    final peerContributions = <String, int>{};
    if (activeItem.engine != null) {
      peerContributions.addAll(activeItem.engine!.peerChunkContributions);
    }

    // Estimate remaining seconds based on overall speed
    int remainingSec = 0;
    final remainingBytes = event.totalBytes - event.totalBytesTransferred;
    if (remainingBytes > 0 && event.overallSpeedMbPerSec > 0.05) {
      remainingSec =
          (remainingBytes / (event.overallSpeedMbPerSec * 1024 * 1024)).ceil();
    }

    if (event.isCompleted && _sessionCompletedAt == null) {
      _sessionCompletedAt = DateTime.now();
    }
    final activeElapsed = _activeElapsedDuration();
    final avgSpeed = TransferProgressSnapshot.computeAverageSpeedMbPerSec(
      totalBytes: event.totalBytesTransferred > 0
          ? event.totalBytesTransferred
          : event.totalBytes,
      elapsed: activeElapsed,
      fallbackSpeedMbPerSec: event.overallSpeedMbPerSec,
    );

    _currentSnapshot = TransferProgressSnapshot(
      sessionId: event.batchId,
      isHost: false,
      status: status,
      progressPercent: event.overallProgressPercent,
      speedMbPerSec: event.overallSpeedMbPerSec,
      bytesTransferred: event.totalBytesTransferred,
      totalBytes: event.totalBytes,
      remainingSeconds: remainingSec,
      completedFiles: event.completedFiles,
      totalFiles: event.totalFiles,
      currentFileName: activeItem.fileInfo.name,
      items: event.items,
      peerChunkContributions: peerContributions,
      isPreviewReady: activeItem.engine?.isPreviewReady ?? false,
      elapsedSeconds: activeElapsed.inSeconds,
      averageSpeedMbPerSec: avgSpeed,
      schedulerMode: _activeCoordinator?.schedulerMode,
    );
    _emitSnapshot();

    final pctInt = event.overallProgressPercent.clamp(0.0, 100.0).round();
    final speedStr = event.overallSpeedMbPerSec > 0
        ? '${event.overallSpeedMbPerSec.toStringAsFixed(1)} MB/s'
        : 'Connecting...';
    final remainingStr = _currentSnapshot!.formattedRemainingTime;

    BackgroundTransferService.instance.updateProgress(
      title:
          'FluxShare — Receiving (${event.completedFiles + 1}/${event.totalFiles}) [$pctInt%]',
      message: '$speedStr • ETA: $remainingStr',
      progress: pctInt,
      maxProgress: 100,
    );

    if (event.isCompleted || event.isCancelled || event.hasFailures) {
      BackgroundTransferService.instance.stopForeground();
    }
  }

  void _handleSingleEngineEvent(TransferProgressEvent event) {
    if (event.status == TransferStatus.completed &&
        _sessionCompletedAt == null) {
      _sessionCompletedAt = DateTime.now();
    }
    final activeElapsed = _activeElapsedDuration();
    final avgSpeed = TransferProgressSnapshot.computeAverageSpeedMbPerSec(
      totalBytes: event.bytesTransferred > 0
          ? event.bytesTransferred
          : event.totalBytes,
      elapsed: activeElapsed,
      fallbackSpeedMbPerSec: event.speedMbPerSec,
    );

    _currentSnapshot = TransferProgressSnapshot(
      sessionId: event.transferId,
      isHost: false,
      status: event.status,
      progressPercent: event.progressPercent,
      speedMbPerSec: event.speedMbPerSec,
      bytesTransferred: event.bytesTransferred,
      totalBytes: event.totalBytes,
      remainingSeconds: event.remainingSeconds,
      completedFiles: event.status == TransferStatus.completed ? 1 : 0,
      totalFiles: 1,
      currentFileName: _activeManifest?.fileName ?? 'File',
      errorMessage: event.errorMessage,
      peerChunkContributions: _activeSingleEngine?.peerChunkContributions ?? {},
      isPreviewReady: event.isPreviewReady,
      elapsedSeconds: activeElapsed.inSeconds,
      averageSpeedMbPerSec: avgSpeed,
      schedulerMode: _activeSingleEngine?.instantiatedSchedulerMode,
    );
    _emitSnapshot();

    final pctInt = event.progressPercent.clamp(0.0, 100.0).round();
    final speedStr = event.speedMbPerSec > 0
        ? '${event.speedMbPerSec.toStringAsFixed(1)} MB/s'
        : 'Connecting...';
    final remainingStr = _currentSnapshot!.formattedRemainingTime;

    BackgroundTransferService.instance.updateProgress(
      title: 'FluxShare — Receiving [$pctInt%]',
      message: '$speedStr • ETA: $remainingStr',
      progress: pctInt,
      maxProgress: 100,
    );

    if (event.status == TransferStatus.completed ||
        event.status == TransferStatus.cancelled ||
        event.status == TransferStatus.failed) {
      BackgroundTransferService.instance.stopForeground();
    }
  }

  void _handleHostControlMessage(Map<String, dynamic> msg) {
    final type = msg['type'] as String?;
    String peerId = msg['peerId'] as String? ?? '';
    if (peerId.isEmpty) {
      if (_hostReceiverProgress.length == 1) {
        peerId = _hostReceiverProgress.keys.first;
      } else if (_activeServer?.connectedReceivers.length == 1) {
        peerId = _activeServer!.connectedReceivers.first.peerId;
      } else {
        peerId = 'receiver';
      }
    }

    // Session validation: reject messages from previous / unrelated sessions
    final incomingSessionId = msg['sessionId'] as String?;
    if (incomingSessionId != null &&
        incomingSessionId.isNotEmpty &&
        _activeSessionId != null &&
        incomingSessionId != _activeSessionId &&
        incomingSessionId != _activeBatchManifest?.batchId) {
      return;
    }

    if (type == 'TRANSFER_PROGRESS') {
      final rawPercent = (msg['percent'] as num?)?.toDouble() ??
          (msg['progress'] as num?)?.toDouble();
      final rawBytes = (msg['bytesTransferred'] as num?)?.toInt();
      final rawSpeed = (msg['speedMbPerSec'] as num?)?.toDouble() ??
          (msg['speedMBps'] as num?)?.toDouble() ??
          (((msg['speedBytesPerSec'] as num?)?.toDouble() ?? 0.0) /
              (1024 * 1024));
      final completedFiles = (msg['completedFiles'] as num?)?.toInt();

      if (completedFiles != null && completedFiles >= 0) {
        _hostReceiverCompletedCount[peerId] = max(
          _hostReceiverCompletedCount[peerId] ?? 0,
          completedFiles,
        );
      }

      // Discard invalid / NaN inputs
      if (rawPercent == null ||
          rawPercent.isNaN ||
          rawPercent.isInfinite ||
          rawPercent < 0.0) return;
      if (rawSpeed.isNaN || rawSpeed.isInfinite) return;

      final totalBytes = _activeBatchManifest?.totalBytes ?? 0;
      final clampedPercent = rawPercent.clamp(0.0, 100.0);
      final clampedBytes = totalBytes > 0
          ? (rawBytes ?? ((clampedPercent / 100.0) * totalBytes).round())
              .clamp(0, totalBytes)
          : max(0, rawBytes ?? 0);

      final currentProgress = _hostReceiverProgress[peerId] ?? 0.0;
      final currentBytes = _hostReceiverBytes[peerId] ?? 0;

      // Drop stale out-of-order progress updates that would regress this receiver's progress
      if (clampedPercent < currentProgress && clampedBytes <= currentBytes) {
        return;
      }

      final effectiveProgress = max(currentProgress, clampedPercent);
      final effectiveBytes = max(currentBytes, clampedBytes);

      _hostReceiverProgress[peerId] = effectiveProgress;
      _hostReceiverBytes[peerId] = effectiveBytes;
      if (rawSpeed >= 0.0) {
        _hostReceiverSpeed[peerId] = rawSpeed;
      }

      _updateHostSnapshot();
    } else if (type == 'TRANSFER_COMPLETED') {
      final fileId = msg['fileId'] as String?;
      final isMultiFileBatch =
          _activeBatchManifest != null && _activeBatchManifest!.totalFiles > 1;

      if (isMultiFileBatch && fileId != null) {
        final set =
            _hostReceiverCompletedFiles.putIfAbsent(peerId, () => <String>{});
        set.add(fileId);
        _hostReceiverCompletedCount[peerId] =
            max(_hostReceiverCompletedCount[peerId] ?? 0, set.length);
        if (set.length < _activeBatchManifest!.totalFiles) {
          // A single file within the multi-file batch completed; do NOT mark the overall receiver completed yet.
          _updateHostSnapshot();
          return;
        }
      }

      _hostReceiverProgress[peerId] = 100.0;
      if (_activeBatchManifest != null) {
        _hostReceiverBytes[peerId] = _activeBatchManifest!.totalBytes;
        _hostReceiverCompletedCount[peerId] = _activeBatchManifest!.totalFiles;
      }
      final rawDurationMs = (msg['durationMs'] as num?)?.toInt();
      final rawElapsedSeconds = (msg['elapsedSeconds'] as num?)?.toInt();
      final rawAvgSpeed = (msg['averageSpeedMbPerSec'] as num?)?.toDouble();
      if (rawDurationMs != null && rawDurationMs > 0) {
        _confirmedReceiverDuration = Duration(milliseconds: rawDurationMs);
      } else if (rawElapsedSeconds != null && rawElapsedSeconds > 0) {
        _confirmedReceiverDuration = Duration(seconds: rawElapsedSeconds);
      }
      if (rawAvgSpeed != null && rawAvgSpeed.isFinite && rawAvgSpeed > 0) {
        _confirmedReceiverAverageSpeed = rawAvgSpeed;
      }
      final rawScheduler = (msg['schedulerMode'] as String?)?.trim();
      if (rawScheduler != null && rawScheduler.isNotEmpty) {
        _confirmedSchedulerMode = rawScheduler;
      }
      debugPrint(
        '[FluxShare-Batch] [TX_COMPLETE_ACK] sessionId=${_activeBatchManifest?.batchId} '
        'peerId=$peerId fileId=$fileId bytes=${_hostReceiverBytes[peerId]} '
        'rxDurationMs=$rawDurationMs rxAvgSpeed=${rawAvgSpeed?.toStringAsFixed(2)} '
        'scheduler=$_confirmedSchedulerMode',
      );
      _updateHostSnapshot();
    } else if (type == 'RECEIVER_JOINED' || type == 'RECEIVER_READY') {
      if (!_hostReceiverProgress.containsKey(peerId)) {
        _hostReceiverProgress[peerId] = 0.0;
        _hostReceiverBytes[peerId] = 0;
      }
      _updateHostSnapshot();
    } else if (type == WsEventTypes.transferPaused) {
      // Ignore self-echoes originating from the local host server.
      if (_activeServer != null &&
          msg['peerId'] == _activeServer!.localPeerId) {
        return;
      }
      if (!_isPaused) {
        _isPaused = true;
        _activeStopwatch.stop();
        _pausedAt ??= DateTime.now();
        _updateHostSnapshot();
      }
    } else if (type == WsEventTypes.transferResumed) {
      // Ignore self-echoes originating from the local host server.
      if (_activeServer != null &&
          msg['peerId'] == _activeServer!.localPeerId) {
        return;
      }
      if (_isPaused) {
        _isPaused = false;
        _activeStopwatch.start();
        if (_pausedAt != null) {
          _totalPausedDuration += DateTime.now().difference(_pausedAt!);
          _pausedAt = null;
        }
        _updateHostSnapshot();
      }
    } else if (type == 'RECEIVER_FAILED') {
      _updateHostSnapshot();
    }
  }

  void _updateHostSnapshot() {
    if (_activeBatchManifest == null) return;

    final connected = _activeServer?.connectedReceivers ?? [];
    final connectedPeerIds = connected.map((c) => c.peerId).toSet();
    final expectedPeerIds = _activeReceivers.map((r) => r.id).toSet();
    final allKnownPeerIds = connectedPeerIds.union(expectedPeerIds);

    // Clean up temporary receivers that disconnected with 0 bytes and were not pre-selected
    _hostReceiverProgress.removeWhere(
      (k, v) =>
          !connectedPeerIds.contains(k) &&
          !expectedPeerIds.contains(k) &&
          (!_hostReceiverBytes.containsKey(k) || _hostReceiverBytes[k] == 0),
    );

    // Ensure all connected or expected receivers are tracked
    for (final id in allKnownPeerIds) {
      _hostReceiverProgress.putIfAbsent(id, () => 0.0);
      _hostReceiverBytes.putIfAbsent(id, () => 0);
    }

    final totalBytes = _activeBatchManifest!.totalBytes;
    final totalFiles = _activeBatchManifest!.totalFiles;

    // Calculate truthful raw aggregate progress across all tracked receivers
    final rawAggregateProgress = _hostReceiverProgress.isNotEmpty
        ? (_hostReceiverProgress.values.reduce((a, b) => a + b) /
                _hostReceiverProgress.length)
            .clamp(0.0, 100.0)
        : 0.0;

    // Maintain monotonic aggregate displayed progress so late joiners do not jump the bar backwards
    _displayedProgressPercent =
        max(_displayedProgressPercent, rawAggregateProgress).clamp(0.0, 100.0);

    // Consistent bytesTransferred derived directly from displayed progress
    final bytesTransferred = totalBytes > 0
        ? ((_displayedProgressPercent / 100.0) * totalBytes)
            .round()
            .clamp(0, totalBytes)
        : 0;

    // Sum of bytes delivered across all receivers
    final totalBytesDelivered =
        _hostReceiverBytes.values.fold(0, (sum, b) => sum + b);

    final reportedSpeed =
        _hostReceiverSpeed.values.fold(0.0, (sum, s) => sum + s);
    double effectiveSpeed = reportedSpeed;

    final now = DateTime.now();
    if (_lastHostSnapshotTime != null) {
      final elapsedMs = now.difference(_lastHostSnapshotTime!).inMilliseconds;
      if (elapsedMs >= 200) {
        final bytesDiff = totalBytesDelivered - _lastHostBytesTransferred;
        if (bytesDiff > 0 && elapsedMs < 10000) {
          final instantSpeed =
              (bytesDiff / (1024 * 1024)) / (elapsedMs / 1000.0);
          if (instantSpeed > effectiveSpeed) {
            effectiveSpeed = instantSpeed;
          }
        }
        if (_lastEffectiveSpeed > 0) {
          effectiveSpeed = 0.7 * effectiveSpeed + 0.3 * _lastEffectiveSpeed;
        }
        _lastHostSnapshotTime = now;
        _lastHostBytesTransferred = totalBytesDelivered;
        _lastEffectiveSpeed = effectiveSpeed;
      }
    } else {
      _lastHostSnapshotTime = now;
      _lastHostBytesTransferred = totalBytesDelivered;
      _lastEffectiveSpeed = effectiveSpeed;
    }

    // Truthful completion decision: require every tracked/expected receiver
    // to report >= 100.0% AND confirmed bytes >= totalBytes (for non-empty files)
    // so a sender can never declare completion while a receiver is at 0 bytes.
    bool receiverConfirmedComplete(String id) {
      final pct = _hostReceiverProgress[id] ?? 0.0;
      if (pct < 100.0) return false;
      if (totalBytes > 0) {
        return (_hostReceiverBytes[id] ?? 0) >= totalBytes;
      }
      return true;
    }

    final hasRequiredReceivers = _activeReceivers.isNotEmpty
        ? expectedPeerIds.every(receiverConfirmedComplete)
        : (connectedPeerIds.isNotEmpty
            ? connectedPeerIds.every(receiverConfirmedComplete)
            : (_hostReceiverProgress.isNotEmpty &&
                _hostReceiverProgress.keys.every(receiverConfirmedComplete)));

    final isAllCompleted = hasRequiredReceivers &&
        _hostReceiverProgress.isNotEmpty &&
        _hostReceiverProgress.keys.every(receiverConfirmedComplete);

    final hasFailed = connected.isNotEmpty &&
        connected.every((r) => r.status == ReceiverStatus.failed);

    if (isAllCompleted) {
      if (_hostCompletedEmitted) return;
      _hostCompletedEmitted = true;
      _activeStopwatch.stop();
      _sessionCompletedAt ??= DateTime.now();
      if (_pausedAt != null) {
        _totalPausedDuration += _sessionCompletedAt!.difference(_pausedAt!);
        _pausedAt = null;
      }
      effectiveSpeed = 0.0;
      final sId = _activeSessionId;
      final bId = _activeBatchManifest?.batchId;
      if (sId != null) {
        unawaited(ManagedTemporaryFileService.instance.cleanupSession(
          sId,
          reason: 'host_transfer_completed',
        ));
      }
      if (bId != null && bId != sId) {
        unawaited(ManagedTemporaryFileService.instance.cleanupSession(
          bId,
          reason: 'host_transfer_completed',
        ));
      }
    }

    // ETA calculation corresponding to the exact same progress metric
    int remainingSec = -1;
    final remainingBytes = totalBytes - bytesTransferred;
    if (isAllCompleted || remainingBytes <= 0) {
      remainingSec = 0;
    } else if (effectiveSpeed > 0.05) {
      remainingSec = (remainingBytes / (effectiveSpeed * 1024 * 1024)).ceil();
    } else {
      remainingSec = -1; // Waiting / unknown ETA
    }

    int completedFiles = 0;
    if (isAllCompleted) {
      completedFiles = totalFiles;
    } else if (_hostReceiverCompletedCount.isNotEmpty) {
      completedFiles =
          _hostReceiverCompletedCount.values.reduce(min).clamp(0, totalFiles);
    }

    final activeElapsed = (isAllCompleted && _confirmedReceiverDuration != null)
        ? _confirmedReceiverDuration!
        : _activeElapsedDuration(now);
    final avgSpeedBytes = isAllCompleted
        ? totalBytes
        : (totalBytesDelivered > 0 ? bytesTransferred : 0);
    final averageSpeedMbPerSec = (isAllCompleted &&
            _confirmedReceiverAverageSpeed != null &&
            _confirmedReceiverAverageSpeed! > 0)
        ? _confirmedReceiverAverageSpeed!
        : TransferProgressSnapshot.computeAverageSpeedMbPerSec(
            totalBytes: isAllCompleted ? totalBytes : avgSpeedBytes,
            elapsed: activeElapsed,
            fallbackSpeedMbPerSec:
                _lastEffectiveSpeed > 0 ? _lastEffectiveSpeed : effectiveSpeed,
          );

    _currentSnapshot = TransferProgressSnapshot(
      sessionId: _activeBatchManifest!.batchId,
      isHost: true,
      status: isAllCompleted
          ? TransferStatus.completed
          : (hasFailed
              ? TransferStatus.failed
              : (_isPaused
                  ? TransferStatus.paused
                  : TransferStatus.transferring)),
      progressPercent: isAllCompleted ? 100.0 : _displayedProgressPercent,
      speedMbPerSec: (isAllCompleted || _isPaused) ? 0.0 : effectiveSpeed,
      bytesTransferred: isAllCompleted ? totalBytes : bytesTransferred,
      totalBytes: totalBytes,
      remainingSeconds: remainingSec,
      completedFiles: completedFiles,
      totalFiles: totalFiles,
      currentFileName: _activeFileInfo?.name ?? '',
      receiverProgressMap: Map.unmodifiable(_hostReceiverProgress),
      connectedReceivers: _activeServer?.connectedReceivers ?? [],
      elapsedSeconds: activeElapsed.inSeconds,
      averageSpeedMbPerSec: averageSpeedMbPerSec,
      schedulerMode: _confirmedSchedulerMode,
    );
    _emitSnapshot();

    final pctInt = _currentSnapshot!.progressPercent.clamp(0.0, 100.0).round();
    final speedStr = effectiveSpeed > 0
        ? '${effectiveSpeed.toStringAsFixed(1)} MB/s'
        : 'Connecting...';
    final remainingStr = _currentSnapshot!.formattedRemainingTime;

    BackgroundTransferService.instance.updateProgress(
      title: isAllCompleted
          ? 'FluxShare — Transfer Completed'
          : 'FluxShare — Hosting Transfer [$pctInt%]',
      message: isAllCompleted
          ? 'All receivers finished downloading'
          : '$speedStr • ETA: $remainingStr',
      progress: pctInt,
      maxProgress: 100,
    );

    if (isAllCompleted) {
      BackgroundTransferService.instance.stopForeground();
    }
  }

  void pause() {
    if (_isPaused) return;
    _isPaused = true;
    _activeStopwatch.stop();
    _pausedAt ??= DateTime.now();
    if (_activeCoordinator != null) {
      _activeCoordinator!.pause();
    } else if (_activeSingleEngine != null) {
      _activeSingleEngine!.pause();
    } else if (_isHost && _activeServer != null) {
      _activeServer!.broadcastMessage({
        'type': WsEventTypes.transferPaused,
        'protocolVersion': kProtocolVersion,
        'sessionId': _activeBatchManifest?.batchId ?? _activeSessionId ?? '',
        'peerId': _activeServer!.localPeerId,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
      _updateHostSnapshot();
    }
    BackgroundTransferService.instance.updateProgress(
      title: 'FluxShare — Transfer Paused',
      message: 'Tap to resume',
      progress: (_currentSnapshot?.progressPercent ?? 0).round(),
      maxProgress: 100,
      force: true,
    );
  }

  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _activeStopwatch.start();
    if (_pausedAt != null) {
      _totalPausedDuration += DateTime.now().difference(_pausedAt!);
      _pausedAt = null;
    }
    if (_activeCoordinator != null) {
      _activeCoordinator!.resume();
    } else if (_activeSingleEngine != null) {
      _activeSingleEngine!.resume();
    } else if (_isHost && _activeServer != null) {
      _activeServer!.broadcastMessage({
        'type': WsEventTypes.transferResumed,
        'protocolVersion': kProtocolVersion,
        'sessionId': _activeBatchManifest?.batchId ?? _activeSessionId ?? '',
        'peerId': _activeServer!.localPeerId,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      });
      _updateHostSnapshot();
    }
  }

  Future<void> cancel() async {
    _isPaused = false;
    await _activeSub?.cancel();
    _activeSub = null;

    if (_activeCoordinator != null) {
      await _activeCoordinator!.cancel();
      _activeCoordinator = null;
    }
    if (_activeSingleEngine != null) {
      await _activeSingleEngine!.cancel();
      _activeSingleEngine = null;
    }
    if (_isHost) {
      DiscoveryService().stopRoomHost();
      RoomManager().expireRoom();
      if (_activeServer != null) {
        _activeServer!.clearBatch();
        _activeServer!.removeControlListener(_handleHostControlMessage);
      }
      final sId = _activeSessionId;
      final bId = _activeBatchManifest?.batchId;
      if (sId != null) {
        await ManagedTemporaryFileService.instance.cleanupSession(
          sId,
          reason: 'host_session_cancelled',
        );
      }
      if (bId != null && bId != sId) {
        await ManagedTemporaryFileService.instance.cleanupSession(
          bId,
          reason: 'host_session_cancelled',
        );
      }
    }

    await BackgroundTransferService.instance.stopForeground();

    if (_currentSnapshot != null) {
      _currentSnapshot = TransferProgressSnapshot(
        sessionId: _currentSnapshot!.sessionId,
        isHost: _isHost,
        status: TransferStatus.cancelled,
        progressPercent: _currentSnapshot!.progressPercent,
        speedMbPerSec: 0.0,
        bytesTransferred: _currentSnapshot!.bytesTransferred,
        totalBytes: _currentSnapshot!.totalBytes,
        remainingSeconds: 0,
        completedFiles: _currentSnapshot!.completedFiles,
        totalFiles: _currentSnapshot!.totalFiles,
        currentFileName: _currentSnapshot!.currentFileName,
      );
      _emitSnapshot();
    }
  }

  void _cleanExistingSession() {
    final oldSessionId = _activeSessionId;
    final oldBatchId = _activeBatchManifest?.batchId;
    if (oldSessionId != null && _isHost) {
      unawaited(ManagedTemporaryFileService.instance.cleanupSession(
        oldSessionId,
        reason: 'host_session_replaced',
      ));
    }
    if (oldBatchId != null && oldBatchId != oldSessionId && _isHost) {
      unawaited(ManagedTemporaryFileService.instance.cleanupSession(
        oldBatchId,
        reason: 'host_session_replaced',
      ));
    }
    _activeSub?.cancel();
    _activeSub = null;
    _serverReceiversSub?.cancel();
    _serverReceiversSub = null;
    _hostReceiverProgress.clear();
    _hostReceiverBytes.clear();
    _hostReceiverSpeed.clear();
    _hostReceiverCompletedFiles.clear();
    _hostReceiverCompletedCount.clear();
    _lastHostSnapshotTime = null;
    _lastHostBytesTransferred = 0;
    _lastEffectiveSpeed = 0.0;
    _displayedProgressPercent = 0.0;
    _sessionStartedAt = null;
    _pausedAt = null;
    _totalPausedDuration = Duration.zero;
    _sessionCompletedAt = null;
    _confirmedReceiverDuration = null;
    _confirmedReceiverAverageSpeed = null;
    _confirmedSchedulerMode = null;
    _activeStopwatch
      ..reset()
      ..start();
    _hostCompletedEmitted = false;
    if (_activeServer != null) {
      _activeServer!.removeControlListener(_handleHostControlMessage);
    }
  }

  void _emitSnapshot() {
    if (_currentSnapshot != null && !_progressController.isClosed) {
      _progressController.add(_currentSnapshot!);
    }
  }

  void dispose() {
    _cleanExistingSession();
    _progressController.close();
  }
}
