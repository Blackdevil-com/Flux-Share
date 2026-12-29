import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'linux_storage_diagnostics_adapter.dart';
import 'macos_storage_diagnostics_adapter.dart';
import 'platform_capabilities.dart';
import 'platform_info.dart';
import 'windows_storage_diagnostics_adapter.dart';

/// Shared Android MethodChannel names preserved for backward compatibility.
const String kAndroidBackgroundServiceChannel =
    'com.example.fluxshare/background_service';
const String kAndroidMulticastLockChannel = 'com.fluxshare/multicast_lock';

/// Android foreground service adapter using the existing native channel.
class AndroidBackgroundExecutionAdapter implements BackgroundExecutionAdapter {
  final MethodChannel _channel;

  const AndroidBackgroundExecutionAdapter({
    MethodChannel channel =
        const MethodChannel(kAndroidBackgroundServiceChannel),
  }) : _channel = channel;

  @override
  bool get isSupported => true;

  @override
  Future<CapabilityResult<bool>> startForeground({
    required String title,
    required String message,
    int progress = 0,
    int maxProgress = 100,
  }) async {
    try {
      final success = await _channel.invokeMethod<bool>(
        'startForegroundService',
        {
          'title': title,
          'message': message,
          'progress': progress,
          'maxProgress': maxProgress,
        },
      );
      return CapabilityResult.supported(success ?? false);
    } on MissingPluginException catch (e) {
      return CapabilityResult.unsupported(
        'Android foreground service plugin unavailable: $e',
      );
    } catch (e) {
      return CapabilityResult.failed(
        'Error starting Android foreground service: $e',
        error: e,
      );
    }
  }

  @override
  Future<CapabilityResult<bool>> updateProgress({
    required String title,
    required String message,
    required int progress,
    int maxProgress = 100,
  }) async {
    try {
      final success = await _channel.invokeMethod<bool>(
        'updateNotification',
        {
          'title': title,
          'message': message,
          'progress': progress,
          'maxProgress': maxProgress,
        },
      );
      return CapabilityResult.supported(success ?? true);
    } on MissingPluginException catch (e) {
      return CapabilityResult.unsupported(
        'Android notification plugin unavailable: $e',
      );
    } catch (e) {
      return CapabilityResult.failed(
        'Error updating Android notification: $e',
        error: e,
      );
    }
  }

  @override
  Future<CapabilityResult<bool>> stopForeground() async {
    try {
      final success =
          await _channel.invokeMethod<bool>('stopForegroundService');
      return CapabilityResult.supported(success ?? true);
    } on MissingPluginException catch (e) {
      return CapabilityResult.unsupported(
        'Android foreground service plugin unavailable: $e',
      );
    } catch (e) {
      return CapabilityResult.failed(
        'Error stopping Android foreground service: $e',
        error: e,
      );
    }
  }
}

/// Safe adapter for iOS and desktop platforms where Android foreground
/// services are unavailable. Never invokes Android MethodChannels.
class UnsupportedBackgroundExecutionAdapter
    implements BackgroundExecutionAdapter {
  final String platformId;

  const UnsupportedBackgroundExecutionAdapter({required this.platformId});

  @override
  bool get isSupported => false;

  @override
  Future<CapabilityResult<bool>> startForeground({
    required String title,
    required String message,
    int progress = 0,
    int maxProgress = 100,
  }) async {
    return CapabilityResult.unsupported(
      'Foreground transfer service is not implemented on $platformId.',
    );
  }

  @override
  Future<CapabilityResult<bool>> updateProgress({
    required String title,
    required String message,
    required int progress,
    int maxProgress = 100,
  }) async {
    return CapabilityResult.unsupported(
      'Foreground transfer notifications are not implemented on $platformId.',
    );
  }

  @override
  Future<CapabilityResult<bool>> stopForeground() async {
    return CapabilityResult.unsupported(
      'Foreground transfer service is not implemented on $platformId.',
    );
  }
}

/// Android WifiManager.MulticastLock + WifiLock adapter.
class AndroidNetworkLockAdapter implements NetworkLockAdapter {
  final MethodChannel _channel;

  const AndroidNetworkLockAdapter({
    MethodChannel channel = const MethodChannel(kAndroidMulticastLockChannel),
  }) : _channel = channel;

  @override
  bool get isSupported => true;

  @override
  Future<CapabilityResult<bool>> acquireLocks() async {
    try {
      final success = await _channel.invokeMethod<bool>('acquireMulticastLock');
      return CapabilityResult.supported(success == true);
    } on MissingPluginException catch (e) {
      return CapabilityResult.unsupported(
        'Android multicast lock plugin unavailable: $e',
      );
    } catch (e) {
      return CapabilityResult.failed(
        'Failed to acquire Android multicast lock: $e',
        error: e,
      );
    }
  }

  @override
  Future<CapabilityResult<bool>> releaseLocks() async {
    try {
      final success = await _channel.invokeMethod<bool>('releaseMulticastLock');
      return CapabilityResult.supported(success ?? true);
    } on MissingPluginException catch (e) {
      return CapabilityResult.unsupported(
        'Android multicast lock plugin unavailable: $e',
      );
    } catch (e) {
      return CapabilityResult.failed(
        'Failed to release Android multicast lock: $e',
        error: e,
      );
    }
  }
}

/// Safe no-op lock adapter for iOS and desktop platforms.
class UnsupportedNetworkLockAdapter implements NetworkLockAdapter {
  final String platformId;

  const UnsupportedNetworkLockAdapter({required this.platformId});

  @override
  bool get isSupported => false;

  @override
  Future<CapabilityResult<bool>> acquireLocks() async {
    return CapabilityResult.unsupported(
      'Android multicast/Wi-Fi locks are not used on $platformId.',
    );
  }

  @override
  Future<CapabilityResult<bool>> releaseLocks() async {
    return CapabilityResult.unsupported(
      'Android multicast/Wi-Fi locks are not used on $platformId.',
    );
  }
}

/// Default cross-platform storage path adapter preserving Android public
/// Downloads resolution and falling back to OS Downloads/Documents elsewhere.
class DefaultStoragePathAdapter implements StoragePathAdapter {
  final MethodChannel _channel;
  final String platformId;

  const DefaultStoragePathAdapter({
    MethodChannel channel =
        const MethodChannel(kAndroidBackgroundServiceChannel),
    String? platformId,
  })  : _channel = channel,
        platformId = platformId ?? '';

  String get _effectivePlatformId =>
      platformId.isNotEmpty ? platformId : PlatformInfo.currentPlatformId;

  @override
  bool get supportsMediaIndexing => _effectivePlatformId == 'android';

  @override
  Future<Directory> getReceivedFilesDirectory() async {
    if (_effectivePlatformId == 'android') {
      try {
        final publicDownloadDir = Directory('/storage/emulated/0/Download');
        if (await publicDownloadDir.exists()) {
          final fluxDir = Directory('/storage/emulated/0/Download/FluxShare');
          if (!await fluxDir.exists()) {
            await fluxDir.create(recursive: true);
          }
          return fluxDir;
        }
      } catch (e) {
        debugPrint(
            '[StoragePathAdapter] Public Download folder unavailable: $e');
      }

      try {
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) {
          final fluxDir = Directory('${extDir.path}/FluxShare');
          if (!await fluxDir.exists()) {
            await fluxDir.create(recursive: true);
          }
          return fluxDir;
        }
      } catch (e) {
        debugPrint('[StoragePathAdapter] External storage unavailable: $e');
      }
    }

    try {
      final dlDir = await getDownloadsDirectory();
      if (dlDir != null) {
        final fluxDir = Directory('${dlDir.path}/FluxShare');
        if (!await fluxDir.exists()) {
          await fluxDir.create(recursive: true);
        }
        return fluxDir;
      }
    } catch (e) {
      debugPrint('[StoragePathAdapter] getDownloadsDirectory error: $e');
    }

    final docDir = await getApplicationDocumentsDirectory();
    final fluxDir = Directory('${docDir.path}/FluxShare');
    if (!await fluxDir.exists()) {
      await fluxDir.create(recursive: true);
    }
    return fluxDir;
  }

  @override
  Future<CapabilityResult<bool>> indexMediaFile(String filePath) async {
    if (!supportsMediaIndexing) {
      return CapabilityResult.unsupported(
        'MediaScanner indexing is only supported on android (current: $_effectivePlatformId).',
      );
    }

    try {
      await _channel.invokeMethod('scanMediaFile', {'path': filePath});
      return CapabilityResult.supported(true);
    } on MissingPluginException catch (e) {
      return CapabilityResult.unsupported(
        'Android MediaScanner plugin unavailable: $e',
      );
    } catch (e) {
      return CapabilityResult.failed(
        'MediaScanner scan error: $e',
        error: e,
      );
    }
  }
}

/// Default storage diagnostics adapter using Android StatFs when available
/// and explicitly reporting `unsupported` on iOS/desktop platforms until
/// native adapters are added in platform-specific branches.
class DefaultStorageDiagnosticsAdapter implements StorageDiagnosticsAdapter {
  final MethodChannel _channel;
  final String platformId;

  const DefaultStorageDiagnosticsAdapter({
    MethodChannel channel =
        const MethodChannel(kAndroidBackgroundServiceChannel),
    String? platformId,
  })  : _channel = channel,
        platformId = platformId ?? '';

  String get _effectivePlatformId =>
      platformId.isNotEmpty ? platformId : PlatformInfo.currentPlatformId;

  @override
  bool get supportsAvailableSpaceQuery => _effectivePlatformId == 'android';

  @override
  Future<CapabilityResult<int>> getAvailableStorageBytes(String path) async {
    if (!supportsAvailableSpaceQuery) {
      return CapabilityResult.unsupported(
        'Free disk-space query is not yet implemented on $_effectivePlatformId.',
      );
    }

    try {
      final result = await _channel.invokeMethod<int>(
        'getAvailableStorageBytes',
        {'path': path},
      );
      if (result == null) {
        return CapabilityResult.failed(
          'Android StatFs returned null for path: $path',
        );
      }
      return CapabilityResult.supported(result);
    } on MissingPluginException catch (e) {
      return CapabilityResult.unsupported(
        'Android StatFs plugin unavailable: $e',
      );
    } catch (e) {
      return CapabilityResult.failed(
        'Native StatFs call error: $e',
        error: e,
      );
    }
  }
}

/// Factory helpers selecting the right adapter for the current host OS.
class PlatformAdapterFactory {
  const PlatformAdapterFactory._();

  static BackgroundExecutionAdapter createBackgroundExecutionAdapter() {
    if (PlatformInfo.isAndroid) {
      return const AndroidBackgroundExecutionAdapter();
    }
    return UnsupportedBackgroundExecutionAdapter(
      platformId: PlatformInfo.currentPlatformId,
    );
  }

  static NetworkLockAdapter createNetworkLockAdapter() {
    if (PlatformInfo.isAndroid) {
      return const AndroidNetworkLockAdapter();
    }
    return UnsupportedNetworkLockAdapter(
      platformId: PlatformInfo.currentPlatformId,
    );
  }

  static StoragePathAdapter createStoragePathAdapter() {
    return const DefaultStoragePathAdapter();
  }

  static StorageDiagnosticsAdapter createStorageDiagnosticsAdapter() {
    if (PlatformInfo.isWindows) {
      return WindowsStorageDiagnosticsAdapter();
    }
    if (PlatformInfo.isLinux) {
      return LinuxStorageDiagnosticsAdapter();
    }
    if (PlatformInfo.isMacOS) {
      return MacosStorageDiagnosticsAdapter();
    }
    return const DefaultStorageDiagnosticsAdapter();
  }
}
