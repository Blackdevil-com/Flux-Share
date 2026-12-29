import 'dart:io';
import 'package:flutter/foundation.dart';
import '../platform/platform_adapters.dart';
import '../platform/platform_capabilities.dart';
import 'storage_diagnostics_service.dart';

/// Centralized service for determining user-accessible destination directories
/// and managing system media indexing across platforms.
class StoragePathService {
  static StoragePathAdapter _adapter =
      PlatformAdapterFactory.createStoragePathAdapter();

  /// Active platform storage path adapter. Swappable for testing or desktop
  /// platform implementations.
  static StoragePathAdapter get adapter => _adapter;

  @visibleForTesting
  static set adapter(StoragePathAdapter value) => _adapter = value;

  @visibleForTesting
  static void resetAdapterForTesting() {
    _adapter = PlatformAdapterFactory.createStoragePathAdapter();
    customSaveDirectory = null;
    customScanFileHandler = null;
  }

  @visibleForTesting
  static Directory? customSaveDirectory;

  @visibleForTesting
  static Future<void> Function(String path)? customScanFileHandler;

  /// Returns whether OS media indexing (e.g., Android MediaScanner) is supported.
  static bool get supportsMediaIndexing => _adapter.supportsMediaIndexing;

  /// Returns the user-accessible directory where received files should be stored.
  /// Delegates OS-specific directory selection to [adapter].
  static Future<Directory> getReceivedFilesDirectory() async {
    if (customSaveDirectory != null) {
      if (!await customSaveDirectory!.exists()) {
        await customSaveDirectory!.create(recursive: true);
      }
      return customSaveDirectory!;
    }

    return _adapter.getReceivedFilesDirectory();
  }

  /// Triggers OS media indexing where supported and returns an explicit
  /// [CapabilityResult] distinguishing unsupported platforms from failures.
  static Future<CapabilityResult<bool>> scanFileWithResult(
    String filePath,
  ) async {
    if (customScanFileHandler != null) {
      await customScanFileHandler!(filePath);
      return CapabilityResult.supported(true);
    }

    final result = await _adapter.indexMediaFile(filePath);
    if (result.isSupported) {
      debugPrint(
          '[StoragePathService] MediaScanner scan requested for: $filePath');
    } else if (result.isUnsupported) {
      debugPrint('[StoragePathService] ${result.message}');
    } else {
      debugPrint(
          '[StoragePathService] MediaScanner scan error: ${result.message}');
    }
    return result;
  }

  /// Triggers Android's MediaScannerConnection to index the saved file
  /// so that it appears immediately in the Files app, Gallery, and Downloads app.
  static Future<void> scanFile(String filePath) async {
    await scanFileWithResult(filePath);
  }

  /// Queries the available bytes on the filesystem backing the received files directory.
  static Future<int?> getAvailableStorageBytes() async {
    try {
      final dir = await getReceivedFilesDirectory();
      return await StorageDiagnosticsService()
          .getAvailableStorageBytes(dir.path);
    } catch (e) {
      debugPrint('[StoragePathService] getAvailableStorageBytes error: $e');
      return null;
    }
  }
}
