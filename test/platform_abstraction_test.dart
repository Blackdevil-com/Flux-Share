import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/models/device.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/network/multicast_lock_service.dart';
import 'package:fluxshare/platform/platform_adapters.dart';
import 'package:fluxshare/platform/platform_capabilities.dart';
import 'package:fluxshare/platform/platform_info.dart';
import 'package:fluxshare/services/background_transfer_service.dart';
import 'package:fluxshare/services/storage_diagnostics_service.dart';
import 'package:fluxshare/services/storage_path_service.dart';

class _FakeBackgroundAdapter implements BackgroundExecutionAdapter {
  @override
  final bool isSupported;
  CapabilityResult<bool> startResult;
  CapabilityResult<bool> updateResult;
  CapabilityResult<bool> stopResult;
  int startCalls = 0;
  int updateCalls = 0;
  int stopCalls = 0;

  _FakeBackgroundAdapter({
    required this.isSupported,
    CapabilityResult<bool>? startResult,
    CapabilityResult<bool>? updateResult,
    CapabilityResult<bool>? stopResult,
  })  : startResult = startResult ?? CapabilityResult.supported(true),
        updateResult = updateResult ?? CapabilityResult.supported(true),
        stopResult = stopResult ?? CapabilityResult.supported(true);

  @override
  Future<CapabilityResult<bool>> startForeground({
    required String title,
    required String message,
    int progress = 0,
    int maxProgress = 100,
  }) async {
    startCalls++;
    return startResult;
  }

  @override
  Future<CapabilityResult<bool>> updateProgress({
    required String title,
    required String message,
    required int progress,
    int maxProgress = 100,
  }) async {
    updateCalls++;
    return updateResult;
  }

  @override
  Future<CapabilityResult<bool>> stopForeground() async {
    stopCalls++;
    return stopResult;
  }
}

class _FakeNetworkLockAdapter implements NetworkLockAdapter {
  @override
  final bool isSupported;
  CapabilityResult<bool> acquireResult;
  CapabilityResult<bool> releaseResult;
  int acquireCalls = 0;
  int releaseCalls = 0;

  _FakeNetworkLockAdapter({
    required this.isSupported,
    CapabilityResult<bool>? acquireResult,
    CapabilityResult<bool>? releaseResult,
  })  : acquireResult = acquireResult ?? CapabilityResult.supported(true),
        releaseResult = releaseResult ?? CapabilityResult.supported(true);

  @override
  Future<CapabilityResult<bool>> acquireLocks() async {
    acquireCalls++;
    return acquireResult;
  }

  @override
  Future<CapabilityResult<bool>> releaseLocks() async {
    releaseCalls++;
    return releaseResult;
  }
}

class _FakeStoragePathAdapter implements StoragePathAdapter {
  final Directory directory;
  @override
  final bool supportsMediaIndexing;
  CapabilityResult<bool> indexResult;
  final bool throwOnDirectory;

  _FakeStoragePathAdapter({
    required this.directory,
    this.supportsMediaIndexing = false,
    CapabilityResult<bool>? indexResult,
    this.throwOnDirectory = false,
  }) : indexResult = indexResult ??
            CapabilityResult.unsupported('Media indexing unsupported');

  @override
  Future<Directory> getReceivedFilesDirectory() async {
    if (throwOnDirectory) {
      throw const FileSystemException('Permission denied');
    }
    return directory;
  }

  @override
  Future<CapabilityResult<bool>> indexMediaFile(String filePath) async {
    return indexResult;
  }
}

class _FakeStorageDiagnosticsAdapter implements StorageDiagnosticsAdapter {
  @override
  final bool supportsAvailableSpaceQuery;
  CapabilityResult<int> result;

  _FakeStorageDiagnosticsAdapter({
    required this.supportsAvailableSpaceQuery,
    required this.result,
  });

  @override
  Future<CapabilityResult<int>> getAvailableStorageBytes(String path) async {
    return result;
  }
}

void main() {
  group('PlatformInfo & DevicePlatform identification', () {
    test('normalizes canonical identifiers for all 5 platforms and unknown',
        () {
      expect(PlatformInfo.normalizePlatformId('Android'), 'android');
      expect(PlatformInfo.normalizePlatformId('ios'), 'ios');
      expect(PlatformInfo.normalizePlatformId('iPhone'), 'ios');
      expect(PlatformInfo.normalizePlatformId('Windows'), 'windows');
      expect(PlatformInfo.normalizePlatformId('win32'), 'windows');
      expect(PlatformInfo.normalizePlatformId('PC'), 'windows');
      expect(PlatformInfo.normalizePlatformId('Linux'), 'linux');
      expect(PlatformInfo.normalizePlatformId('macOS'), 'macos');
      expect(PlatformInfo.normalizePlatformId('darwin'), 'macos');
      expect(PlatformInfo.normalizePlatformId('osx'), 'macos');
      expect(PlatformInfo.normalizePlatformId(''), 'unknown');
      expect(PlatformInfo.normalizePlatformId('freebsd'), 'unknown');
    });

    test('DevicePlatform.fromString never defaults unknown to Android', () {
      expect(DevicePlatform.fromString('android'), DevicePlatform.Android);
      expect(DevicePlatform.fromString('iPhone'), DevicePlatform.iPhone);
      expect(DevicePlatform.fromString('ios'), DevicePlatform.iPhone);
      expect(DevicePlatform.fromString('windows'), DevicePlatform.Windows);
      expect(DevicePlatform.fromString('pc'), DevicePlatform.Windows);
      expect(DevicePlatform.fromString('linux'), DevicePlatform.Linux);
      expect(DevicePlatform.fromString('macos'), DevicePlatform.macOS);
      expect(DevicePlatform.fromString('darwin'), DevicePlatform.macOS);
      expect(DevicePlatform.fromString(''), DevicePlatform.Unknown);
      expect(DevicePlatform.fromString('plan9'), DevicePlatform.Unknown);
    });

    test('DevicePlatform.displayName preserves legacy labels and adds new OSes',
        () {
      expect(DevicePlatform.iPhone.displayName, 'iPhone');
      expect(DevicePlatform.Android.displayName, 'Android');
      expect(DevicePlatform.Windows.displayName, 'Windows');
      expect(DevicePlatform.Linux.displayName, 'Linux');
      expect(DevicePlatform.macOS.displayName, 'macOS');
      expect(DevicePlatform.Unknown.displayName, 'Unknown');
    });

    test('LocalServer.platform uses PlatformInfo canonical ID', () {
      expect(LocalServer().platform, PlatformInfo.currentPlatformId);
      expect(
        ['android', 'ios', 'windows', 'linux', 'macos', 'unknown'],
        contains(LocalServer().platform),
      );
    });
  });

  group('CapabilityResult & unsupported desktop/iOS adapters', () {
    test('distinguishes supported, unsupported, and failed outcomes', () {
      final ok = CapabilityResult.supported(1024);
      final unsup = CapabilityResult<int>.unsupported('Not implemented');
      final fail = CapabilityResult<int>.failed('I/O error');

      expect(ok.isSupported, isTrue);
      expect(ok.value, 1024);
      expect(unsup.isUnsupported, isTrue);
      expect(unsup.value, isNull);
      expect(fail.isFailed, isTrue);
      expect(fail.message, 'I/O error');
    });

    test('UnsupportedBackgroundExecutionAdapter never throws or claims support',
        () async {
      const adapter = UnsupportedBackgroundExecutionAdapter(
        platformId: 'windows',
      );
      expect(adapter.isSupported, isFalse);
      expect(
        (await adapter.startForeground(title: 'T', message: 'M')).isUnsupported,
        isTrue,
      );
      expect(
        (await adapter.updateProgress(title: 'T', message: 'M', progress: 50))
            .isUnsupported,
        isTrue,
      );
      expect((await adapter.stopForeground()).isUnsupported, isTrue);
    });

    test('UnsupportedNetworkLockAdapter reports unsupported explicitly',
        () async {
      const adapter = UnsupportedNetworkLockAdapter(platformId: 'ios');
      expect(adapter.isSupported, isFalse);
      expect((await adapter.acquireLocks()).isUnsupported, isTrue);
      expect((await adapter.releaseLocks()).isUnsupported, isTrue);
    });

    test('DefaultStorageDiagnosticsAdapter reports unsupported off Android',
        () async {
      for (final os in ['ios', 'windows', 'linux', 'macos']) {
        final adapter = DefaultStorageDiagnosticsAdapter(platformId: os);
        expect(adapter.supportsAvailableSpaceQuery, isFalse);
        final res = await adapter.getAvailableStorageBytes('.');
        expect(res.isUnsupported, isTrue);
        expect(res.message, contains(os));
      }
    });

    test(
        'DefaultStoragePathAdapter reports media indexing unsupported off Android',
        () async {
      for (final os in ['ios', 'windows', 'linux', 'macos']) {
        final adapter = DefaultStoragePathAdapter(platformId: os);
        expect(adapter.supportsMediaIndexing, isFalse);
        final res = await adapter.indexMediaFile('test.bin');
        expect(res.isUnsupported, isTrue);
      }
    });
  });

  group('Service delegation through platform adapters', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fluxshare_plat_test_');
      StoragePathService.resetAdapterForTesting();
      StorageDiagnosticsService().resetAdapterForTesting();
      BackgroundTransferService.instance.resetAdapterForTesting();
      MulticastLockService.resetForTesting();
    });

    tearDown(() async {
      StoragePathService.resetAdapterForTesting();
      StorageDiagnosticsService().resetAdapterForTesting();
      BackgroundTransferService.instance.resetAdapterForTesting();
      MulticastLockService.resetForTesting();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('StoragePathService delegates resolution and indexing results',
        () async {
      StoragePathService.adapter = _FakeStoragePathAdapter(
        directory: tempDir,
        supportsMediaIndexing: true,
        indexResult: CapabilityResult.supported(true),
      );

      expect(StoragePathService.supportsMediaIndexing, isTrue);
      final dir = await StoragePathService.getReceivedFilesDirectory();
      expect(dir.path, tempDir.path);
      expect((await StoragePathService.scanFileWithResult('a.bin')).isSupported,
          isTrue);
    });

    test('StoragePathService propagates directory permission errors', () async {
      StoragePathService.adapter = _FakeStoragePathAdapter(
        directory: tempDir,
        throwOnDirectory: true,
      );

      await expectLater(
        StoragePathService.getReceivedFilesDirectory(),
        throwsA(isA<FileSystemException>()),
      );
    });

    test(
        'StorageDiagnosticsService exposes supported/unsupported/failed states',
        () async {
      final service = StorageDiagnosticsService();

      service.adapter = _FakeStorageDiagnosticsAdapter(
        supportsAvailableSpaceQuery: true,
        result: CapabilityResult.supported(500 * 1024 * 1024),
      );
      expect(service.supportsAvailableSpaceQuery, isTrue);
      expect((await service.checkAvailableStorage(tempDir.path)).value,
          500 * 1024 * 1024);
      expect(await service.getAvailableStorageBytes(tempDir.path),
          500 * 1024 * 1024);

      service.adapter = _FakeStorageDiagnosticsAdapter(
        supportsAvailableSpaceQuery: false,
        result: CapabilityResult.unsupported('No StatFs on windows'),
      );
      final unsup = await service.checkAvailableStorage(tempDir.path);
      expect(unsup.isUnsupported, isTrue);
      expect(await service.getAvailableStorageBytes(tempDir.path), isNull);

      service.adapter = _FakeStorageDiagnosticsAdapter(
        supportsAvailableSpaceQuery: true,
        result: CapabilityResult.failed('StatFs failed'),
      );
      final fail = await service.checkAvailableStorage(tempDir.path);
      expect(fail.isFailed, isTrue);
      expect(await service.getAvailableStorageBytes(tempDir.path), isNull);
    });

    test('BackgroundTransferService delegates lifecycle and failure cleanly',
        () async {
      final service = BackgroundTransferService.instance;
      final fake = _FakeBackgroundAdapter(isSupported: true);
      service.adapter = fake;

      expect(service.isSupported, isTrue);
      expect(await service.startForeground(title: 'T', message: 'M'), isTrue);
      expect(service.isRunning, isTrue);
      await service.updateProgress(title: 'T', message: 'M', progress: 40);
      expect(fake.updateCalls, 1);
      expect(await service.stopForeground(), isTrue);
      expect(service.isRunning, isFalse);

      final failFake = _FakeBackgroundAdapter(
        isSupported: true,
        startResult: CapabilityResult.failed('boom'),
      );
      service.adapter = failFake;
      expect(await service.startForeground(title: 'T', message: 'M'), isFalse);
      expect(service.isRunning, isFalse);
    });

    test('MulticastLockService preserves reference counting via adapter',
        () async {
      final fake = _FakeNetworkLockAdapter(isSupported: true);
      MulticastLockService.adapter = fake;

      expect(MulticastLockService.isSupported, isTrue);
      expect(await MulticastLockService.acquire(), isTrue);
      expect(await MulticastLockService.acquire(), isTrue);
      expect(fake.acquireCalls, 1);
      expect(MulticastLockService.refCount, 2);

      await MulticastLockService.release();
      expect(fake.releaseCalls, 0);
      expect(MulticastLockService.isHeld, isTrue);

      await MulticastLockService.release();
      expect(fake.releaseCalls, 1);
      expect(MulticastLockService.isHeld, isFalse);
    });
  });
}
