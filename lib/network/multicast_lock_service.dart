import 'package:flutter/foundation.dart';
import '../platform/platform_adapters.dart';
import '../platform/platform_capabilities.dart';

/// Service managing the Android WifiManager.MulticastLock platform capability.
/// Delegates OS-specific calls to [NetworkLockAdapter] so iOS and desktop
/// platforms never invoke Android MethodChannels.
class MulticastLockService {
  static NetworkLockAdapter _adapter =
      PlatformAdapterFactory.createNetworkLockAdapter();
  static int _refCount = 0;
  static bool _isHeld = false;

  static NetworkLockAdapter get adapter => _adapter;

  @visibleForTesting
  static set adapter(NetworkLockAdapter value) => _adapter = value;

  static bool get isSupported => _adapter.isSupported;
  static bool get isHeld => _isHeld;
  static int get refCount => _refCount;

  @visibleForTesting
  static void resetForTesting() {
    _adapter = PlatformAdapterFactory.createNetworkLockAdapter();
    _refCount = 0;
    _isHeld = false;
  }

  /// Acquires MulticastLock if supported. Reference counted.
  static Future<bool> acquire() async {
    _refCount++;
    if (!_adapter.isSupported) {
      _isHeld = true;
      return true;
    }

    if (_refCount == 1) {
      final result = await _adapter.acquireLocks();
      if (result.isSupported) {
        _isHeld = result.value == true;
        debugPrint(
            '[FluxShare-Network] [MulticastLock] Acquired native lock (refCount: $_refCount, success: $_isHeld)');
      } else {
        _isHeld = false;
        debugPrint(
            '[FluxShare-Network] [MulticastLock] Warning: ${result.message}');
      }
      return _isHeld;
    }
    return _isHeld;
  }

  /// Releases MulticastLock if currently held and reference count reaches 0.
  static Future<void> release() async {
    if (_refCount > 0) {
      _refCount--;
    }

    if (!_adapter.isSupported) {
      if (_refCount == 0) _isHeld = false;
      return;
    }

    if (_refCount == 0 && _isHeld) {
      try {
        final result = await _adapter.releaseLocks();
        if (result.isSupported) {
          debugPrint(
              '[FluxShare-Network] [MulticastLock] Released native lock (refCount: 0)');
        } else {
          debugPrint(
              '[FluxShare-Network] [MulticastLock] Warning: ${result.message}');
        }
      } finally {
        _isHeld = false;
      }
    } else {
      debugPrint(
          '[FluxShare-Network] [MulticastLock] Decremented refCount to $_refCount (lock held: $_isHeld)');
    }
  }

  /// Force releases all held locks regardless of reference count.
  static Future<void> forceReleaseAll() async {
    _refCount = 0;
    if (!_adapter.isSupported) {
      _isHeld = false;
      return;
    }
    try {
      final result = await _adapter.releaseLocks();
      if (result.isSupported) {
        debugPrint(
            '[FluxShare-Network] [MulticastLock] Force released all locks');
      } else {
        debugPrint(
            '[FluxShare-Network] [MulticastLock] Warning: ${result.message}');
      }
    } finally {
      _isHeld = false;
    }
  }
}
