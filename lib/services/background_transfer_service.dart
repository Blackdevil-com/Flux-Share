import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../platform/platform_adapters.dart';
import '../platform/platform_capabilities.dart';

/// Platform bridge for managing the Android Foreground Service, WakeLock,
/// and ongoing notification during background file transfers.
/// Delegates OS-specific execution to [BackgroundExecutionAdapter].
class BackgroundTransferService {
  static const MethodChannel _channel =
      MethodChannel(kAndroidBackgroundServiceChannel);

  static final BackgroundTransferService _instance =
      BackgroundTransferService._internal();

  factory BackgroundTransferService() => _instance;
  static BackgroundTransferService get instance => _instance;

  BackgroundExecutionAdapter _adapter =
      PlatformAdapterFactory.createBackgroundExecutionAdapter();

  BackgroundExecutionAdapter get adapter => _adapter;

  @visibleForTesting
  set adapter(BackgroundExecutionAdapter value) => _adapter = value;

  @visibleForTesting
  void resetAdapterForTesting() {
    _adapter = PlatformAdapterFactory.createBackgroundExecutionAdapter();
    _isRunning = false;
    _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  }

  final List<VoidCallback> _cancelListeners = [];
  bool _isRunning = false;
  DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  BackgroundTransferService._internal() {
    if (_adapter.isSupported) {
      _channel.setMethodCallHandler(_handleMethodCall);
    }
  }

  bool get isSupported => _adapter.isSupported;
  bool get isRunning => _isRunning;

  /// Register a callback to be invoked when the user taps "Cancel" on the notification.
  void addCancelListener(VoidCallback listener) {
    if (!_cancelListeners.contains(listener)) {
      _cancelListeners.add(listener);
    }
  }

  /// Remove a cancel callback.
  void removeCancelListener(VoidCallback listener) {
    _cancelListeners.remove(listener);
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onNotificationCancel') {
      debugPrint(
          '[BackgroundTransferService] Cancel action received from notification');
      for (final listener in List<VoidCallback>.from(_cancelListeners)) {
        try {
          listener();
        } catch (e) {
          debugPrint('[BackgroundTransferService] Listener error: $e');
        }
      }
    }
  }

  /// Starts the Android foreground service with a persistent ongoing notification and partial wake lock.
  Future<bool> startForeground({
    required String title,
    required String message,
    int progress = 0,
    int maxProgress = 100,
  }) async {
    final result = await _adapter.startForeground(
      title: title,
      message: message,
      progress: progress,
      maxProgress: maxProgress,
    );
    if (result.isUnsupported) {
      _isRunning = false;
      return true;
    }
    if (result.isFailed) {
      debugPrint('[BackgroundTransferService] ${result.message}');
      _isRunning = false;
      return false;
    }
    _isRunning = result.value ?? false;
    return _isRunning;
  }

  /// Updates the foreground notification with current progress, speed, and ETA.
  /// Automatically throttles updates to avoid flooding Android's NotificationManager.
  Future<void> updateProgress({
    required String title,
    required String message,
    required int progress,
    int maxProgress = 100,
    bool force = false,
  }) async {
    if (!_adapter.isSupported || !_isRunning) return;

    final now = DateTime.now();
    if (!force && now.difference(_lastUpdate).inMilliseconds < 450) {
      return;
    }
    _lastUpdate = now;

    final result = await _adapter.updateProgress(
      title: title,
      message: message,
      progress: progress,
      maxProgress: maxProgress,
    );
    if (result.isFailed) {
      debugPrint('[BackgroundTransferService] ${result.message}');
    }
  }

  /// Stops the Android foreground service and releases all WakeLocks.
  Future<bool> stopForeground() async {
    _isRunning = false;
    final result = await _adapter.stopForeground();
    if (result.isUnsupported) return true;
    if (result.isFailed) {
      debugPrint('[BackgroundTransferService] ${result.message}');
      return false;
    }
    return result.value ?? true;
  }
}
