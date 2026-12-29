import 'dart:io';

/// Explicit outcome classification for platform-dependent capability calls.
///
/// Distinguishes between a capability that succeeded, one that is genuinely
/// unsupported on the current operating system, and one that failed at runtime.
enum PlatformCapabilityStatus {
  supported,
  unsupported,
  failed,
}

/// Typed result wrapper returned by platform capability adapters.
class CapabilityResult<T> {
  final PlatformCapabilityStatus status;
  final T? value;
  final String? message;
  final Object? error;

  const CapabilityResult._({
    required this.status,
    this.value,
    this.message,
    this.error,
  });

  factory CapabilityResult.supported(T value) {
    return CapabilityResult._(
      status: PlatformCapabilityStatus.supported,
      value: value,
    );
  }

  factory CapabilityResult.unsupported(String reason) {
    return CapabilityResult._(
      status: PlatformCapabilityStatus.unsupported,
      message: reason,
    );
  }

  factory CapabilityResult.failed(String message, {Object? error}) {
    return CapabilityResult._(
      status: PlatformCapabilityStatus.failed,
      message: message,
      error: error,
    );
  }

  bool get isSupported => status == PlatformCapabilityStatus.supported;
  bool get isUnsupported => status == PlatformCapabilityStatus.unsupported;
  bool get isFailed => status == PlatformCapabilityStatus.failed;
}

/// Platform adapter for background transfer execution (e.g., Android foreground
/// service with WakeLock and ongoing notification).
abstract class BackgroundExecutionAdapter {
  bool get isSupported;

  Future<CapabilityResult<bool>> startForeground({
    required String title,
    required String message,
    int progress = 0,
    int maxProgress = 100,
  });

  Future<CapabilityResult<bool>> updateProgress({
    required String title,
    required String message,
    required int progress,
    int maxProgress = 100,
  });

  Future<CapabilityResult<bool>> stopForeground();
}

/// Platform adapter for OS-level multicast / Wi-Fi power-save locks.
abstract class NetworkLockAdapter {
  bool get isSupported;

  Future<CapabilityResult<bool>> acquireLocks();

  Future<CapabilityResult<bool>> releaseLocks();
}

/// Platform adapter for resolving received-file storage directories and
/// triggering optional OS media indexing.
abstract class StoragePathAdapter {
  bool get supportsMediaIndexing;

  Future<Directory> getReceivedFilesDirectory();

  Future<CapabilityResult<bool>> indexMediaFile(String filePath);
}

/// Platform adapter for filesystem diagnostics (e.g., available bytes).
abstract class StorageDiagnosticsAdapter {
  bool get supportsAvailableSpaceQuery;

  Future<CapabilityResult<int>> getAvailableStorageBytes(String path);
}
