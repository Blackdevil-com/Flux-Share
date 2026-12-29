import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

/// Idempotent, order-independent state gate that coordinates receiver `ACCEPT`
/// and host `TRANSFER_START` before allowing any chunk download to begin.
///
/// Guarantees:
/// - Both **Sequence A** (`accept()` -> `onHostTransferStart()`) and
///   **Sequence B** (`onHostTransferStart()` -> `accept()`) trigger the start
///   callback **at most once**.
/// - Rapid repeated presses or duplicate WebSocket `TRANSFER_START` events are
///   safely ignored.
/// - Stale `TRANSFER_START` events carrying a mismatched `sessionId` are
///   ignored so an old session can never prematurely start a new batch.
/// - Optional [verifyHostBatchReady] confirms the host HTTP server actually
///   exposes the expected active batch before chunk requests begin.
class TransferStartGate {
  String? _expectedSessionId;
  bool _userAccepted = false;
  bool _hostStarted = false;
  bool _startInitiated = false;
  Completer<void>? _readyCompleter;

  bool get userAccepted => _userAccepted;
  bool get hostStarted => _hostStarted;
  bool get startInitiated => _startInitiated;
  bool get isReadyToStart => _userAccepted && _hostStarted;
  String? get expectedSessionId => _expectedSessionId;

  /// Binds this gate to a specific batch/session ID and clears prior state.
  void bindSession(String? sessionId) {
    _expectedSessionId =
        (sessionId != null && sessionId.trim().isNotEmpty) ? sessionId : null;
    _userAccepted = false;
    _hostStarted = false;
    _startInitiated = false;
    _readyCompleter = Completer<void>();
  }

  /// Records receiver acceptance. Returns `true` strictly once when both
  /// acceptance and host start are satisfied and the caller should begin the
  /// download.
  bool markUserAccepted() {
    if (_startInitiated) return false;
    _userAccepted = true;
    return _tryInitiate();
  }

  /// Records an incoming host `TRANSFER_START` event.
  ///
  /// When [incomingSessionId] and [expectedSessionId] are both non-empty and
  /// differ, the event is ignored as stale. Returns `true` strictly once when
  /// both acceptance and host start are satisfied.
  bool markHostTransferStarted({String? incomingSessionId}) {
    if (_startInitiated) return false;
    final incoming = incomingSessionId?.trim();
    if (_expectedSessionId != null &&
        incoming != null &&
        incoming.isNotEmpty &&
        incoming != _expectedSessionId) {
      return false;
    }
    _hostStarted = true;
    return _tryInitiate();
  }

  bool _tryInitiate() {
    if (_startInitiated || !_userAccepted || !_hostStarted) return false;
    _startInitiated = true;
    final completer = _readyCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    return true;
  }

  /// Releases the single-flight start lock if starting failed before chunk
  /// transfer began (e.g. host batch returned 404 or was not ready yet),
  /// allowing a safe user-initiated retry.
  void releaseStartLockOnFailure() {
    _startInitiated = false;
    if (!(_readyCompleter == null || _readyCompleter!.isCompleted)) {
      return;
    }
    _readyCompleter = Completer<void>();
  }

  /// Resets all gate state (e.g. decline, disconnect, screen reset).
  void reset() {
    _expectedSessionId = null;
    _userAccepted = false;
    _hostStarted = false;
    _startInitiated = false;
    _readyCompleter = null;
  }

  /// Verifies that the host HTTP server currently serves an active batch
  /// matching [expectedBatchId] (when supplied) before any chunk download
  /// request is fired. Never uses sleeps or blind retry loops.
  static Future<HostBatchReadiness> verifyHostBatchReady({
    required String hostIp,
    required int port,
    String? expectedBatchId,
    http.Client? client,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      final uri = Uri.parse('http://$hostIp:$port/manifests');
      final response = await httpClient.get(uri).timeout(timeout);
      if (response.statusCode != 200) {
        return HostBatchReadiness.notReady(
          statusCode: response.statusCode,
          message: response.statusCode == 404
              ? 'Host reported no active batch (HTTP 404).'
              : 'Host batch endpoint returned HTTP ${response.statusCode}.',
        );
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return const HostBatchReadiness.notReady(
          statusCode: 200,
          message: 'Host returned malformed batch manifest payload.',
        );
      }

      final activeBatchId = decoded['batchId'] as String?;
      if (expectedBatchId != null &&
          expectedBatchId.isNotEmpty &&
          activeBatchId != null &&
          activeBatchId.isNotEmpty &&
          activeBatchId != expectedBatchId) {
        return HostBatchReadiness.notReady(
          statusCode: 409,
          message:
              'Host active batch ($activeBatchId) does not match expected batch ($expectedBatchId).',
        );
      }

      return HostBatchReadiness.ready(batchId: activeBatchId);
    } catch (e) {
      return HostBatchReadiness.notReady(
        statusCode: 0,
        message: 'Could not verify host batch readiness: $e',
      );
    } finally {
      if (ownsClient) {
        httpClient.close();
      }
    }
  }
}

/// Result of [TransferStartGate.verifyHostBatchReady].
class HostBatchReadiness {
  final bool isReady;
  final int statusCode;
  final String? batchId;
  final String? message;

  const HostBatchReadiness._({
    required this.isReady,
    required this.statusCode,
    this.batchId,
    this.message,
  });

  const HostBatchReadiness.ready({String? batchId})
      : this._(isReady: true, statusCode: 200, batchId: batchId);

  const HostBatchReadiness.notReady({
    required int statusCode,
    required String message,
  }) : this._(isReady: false, statusCode: statusCode, message: message);
}
