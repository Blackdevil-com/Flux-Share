import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/models/device.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/platform/platform_adapters.dart';
import 'package:fluxshare/platform/platform_info.dart';
import 'package:fluxshare/platform/windows_storage_diagnostics_adapter.dart';

void main() {
  group('WindowsStorageDiagnosticsAdapter', () {
    test('extractDriveLetter parses valid drive prefixes and rejects invalid',
        () {
      expect(WindowsStorageDiagnosticsAdapter.extractDriveLetter(r'C:\Users'),
          'C');
      expect(WindowsStorageDiagnosticsAdapter.extractDriveLetter('d:/Projects'),
          'D');
      expect(
          WindowsStorageDiagnosticsAdapter.extractDriveLetter('  e:\\  '), 'E');
      expect(WindowsStorageDiagnosticsAdapter.extractDriveLetter(''), isNull);
      expect(
          WindowsStorageDiagnosticsAdapter.extractDriveLetter('/usr/local/bin'),
          isNull);
      expect(
          WindowsStorageDiagnosticsAdapter.extractDriveLetter(
              r'\\server\share'),
          isNull);
    });

    test('returns supported byte count when process succeeds', () async {
      final adapter = WindowsStorageDiagnosticsAdapter(
        processRunner: (exe, args) async {
          expect(exe, 'powershell');
          return ProcessResult(1, 0, '107374182400\r\n', '');
        },
      );

      final result = await adapter.getAvailableStorageBytes(r'D:\FluxShare');
      expect(result.isSupported, isTrue);
      expect(result.value, 107374182400);
    });

    test('returns failed for empty or invalid drive paths', () async {
      final adapter = WindowsStorageDiagnosticsAdapter(
        processRunner: (exe, args) async {
          fail('Should not invoke process for invalid path');
        },
      );

      expect((await adapter.getAvailableStorageBytes('   ')).isFailed, isTrue);
      expect(
        (await adapter.getAvailableStorageBytes(r'\\server\share')).isFailed,
        isTrue,
      );
    });

    test('returns failed on non-zero exit code, bad output, or exception',
        () async {
      final nonZero = WindowsStorageDiagnosticsAdapter(
        processRunner: (exe, args) async =>
            ProcessResult(2, 1, '', 'Drive Z not found'),
      );
      final r1 = await nonZero.getAvailableStorageBytes(r'Z:\Missing');
      expect(r1.isFailed, isTrue);
      expect(r1.message, contains('Drive Z not found'));

      final badOut = WindowsStorageDiagnosticsAdapter(
        processRunner: (exe, args) async =>
            ProcessResult(3, 0, 'not-a-number', ''),
      );
      expect((await badOut.getAvailableStorageBytes(r'C:\')).isFailed, isTrue);

      final throwsErr = WindowsStorageDiagnosticsAdapter(
        processRunner: (exe, args) async =>
            throw const ProcessException('powershell', []),
      );
      expect(
        (await throwsErr.getAvailableStorageBytes(r'C:\')).isFailed,
        isTrue,
      );
    });

    test('live Windows drive query returns positive free space', () async {
      if (!Platform.isWindows) return;
      final adapter = WindowsStorageDiagnosticsAdapter();
      final result =
          await adapter.getAvailableStorageBytes(Directory.current.path);
      expect(result.isSupported, isTrue);
      expect(result.value, isNotNull);
      expect(result.value!, greaterThan(0));
    });
  });

  group('Windows platform integration', () {
    test('reports Windows identity and selects Windows adapters', () {
      if (!Platform.isWindows) return;
      expect(PlatformInfo.isWindows, isTrue);
      expect(PlatformInfo.isDesktop, isTrue);
      expect(PlatformInfo.currentPlatformId, 'windows');
      expect(PlatformInfo.currentDevicePlatform, DevicePlatform.Windows);
      expect(LocalServer().platform, 'windows');

      final diag = PlatformAdapterFactory.createStorageDiagnosticsAdapter();
      expect(diag, isA<WindowsStorageDiagnosticsAdapter>());
      expect(diag.supportsAvailableSpaceQuery, isTrue);

      final bg = PlatformAdapterFactory.createBackgroundExecutionAdapter();
      expect(bg.isSupported, isFalse);

      final lock = PlatformAdapterFactory.createNetworkLockAdapter();
      expect(lock.isSupported, isFalse);
    });
  });
}
