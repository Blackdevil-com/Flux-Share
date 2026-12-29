import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/network/network_utils.dart';
import 'package:fluxshare/platform/macos_storage_diagnostics_adapter.dart';
import 'package:fluxshare/platform/platform_adapters.dart';

class _FakeNetworkInterface implements NetworkInterface {
  @override
  final String name;
  @override
  int get index => 1;
  @override
  final List<InternetAddress> addresses;

  _FakeNetworkInterface(this.name, this.addresses);
}

void main() {
  tearDown(() {
    NetworkUtils.customInterfaces = null;
    NetworkUtils.customLocalIp = null;
  });

  group('MacosStorageDiagnosticsAdapter', () {
    const sampleBsdDf = '''
Filesystem     1024-blocks      Used Available Capacity  Mounted on
/dev/disk3s1s1   482797652 120000000 350000000    26%    /
''';

    test('parseDfOutput converts 1024-byte blocks to exact bytes', () {
      final parsed = MacosStorageDiagnosticsAdapter.parseDfOutput(sampleBsdDf);
      expect(parsed, isNotNull);
      expect(parsed!.totalBytes, 482797652 * 1024);
      expect(parsed.usedBytes, 120000000 * 1024);
      expect(parsed.availableBytes, 350000000 * 1024);
    });

    test('parseDfOutput handles mount paths containing spaces', () {
      const dfWithSpaces = '''
Filesystem 1024-blocks Used Available Capacity Mounted on
/dev/disk4s1 100000 25000 75000 25% /Volumes/My Backup Drive
''';
      final parsed = MacosStorageDiagnosticsAdapter.parseDfOutput(dfWithSpaces);
      expect(parsed, isNotNull);
      expect(parsed!.totalBytes, 100000 * 1024);
      expect(parsed.availableBytes, 75000 * 1024);
    });

    test('parseDfOutput rejects malformed, truncated, or negative output', () {
      expect(MacosStorageDiagnosticsAdapter.parseDfOutput(''), isNull);
      expect(
        MacosStorageDiagnosticsAdapter.parseDfOutput('Filesystem 1024-blocks'),
        isNull,
      );
      expect(
        MacosStorageDiagnosticsAdapter.parseDfOutput(
          'Header\n/dev/disk3s1 bad used avail 20% /',
        ),
        isNull,
      );
      expect(
        MacosStorageDiagnosticsAdapter.parseDfOutput(
          'Header\n/dev/disk3s1 100 10 -5 20% /',
        ),
        isNull,
      );
      expect(
        MacosStorageDiagnosticsAdapter.parseDfOutput(
          'Header\n/dev/disk3s1 100 10',
        ),
        isNull,
      );
    });

    test('uses BSD df -k -P (never GNU -B1) and returns bytes', () async {
      final adapter = MacosStorageDiagnosticsAdapter(
        processRunner: (exe, args) async {
          expect(exe, 'df');
          expect(args, ['-k', '-P', '/Users/dev/Downloads']);
          expect(args, isNot(contains('-B1')));
          return ProcessResult(1, 0, sampleBsdDf, '');
        },
      );

      final result =
          await adapter.getAvailableStorageBytes('/Users/dev/Downloads');
      expect(result.isSupported, isTrue);
      expect(result.value, 350000000 * 1024);
    });

    test('returns failed on empty path without invoking process', () async {
      final adapter = MacosStorageDiagnosticsAdapter(
        processRunner: (exe, args) async {
          fail('Should not invoke df for an empty path');
        },
      );

      expect((await adapter.getAvailableStorageBytes('   ')).isFailed, isTrue);
    });

    test('returns failed on non-zero exit code, bad output, or missing df',
        () async {
      final nonZero = MacosStorageDiagnosticsAdapter(
        processRunner: (exe, args) async =>
            ProcessResult(2, 1, '', 'df: /missing: No such file or directory'),
      );
      final r1 = await nonZero.getAvailableStorageBytes('/missing');
      expect(r1.isFailed, isTrue);
      expect(r1.message, contains('No such file or directory'));

      final badOut = MacosStorageDiagnosticsAdapter(
        processRunner: (exe, args) async =>
            ProcessResult(3, 0, 'invalid output', ''),
      );
      expect((await badOut.getAvailableStorageBytes('/tmp')).isFailed, isTrue);

      final missingExe = MacosStorageDiagnosticsAdapter(
        processRunner: (exe, args) async => throw const ProcessException(
          'df',
          ['-k', '-P', '/tmp'],
          'No such file',
        ),
      );
      final r3 = await missingExe.getAvailableStorageBytes('/tmp');
      expect(r3.isFailed, isTrue);
      expect(r3.message, contains('Failed to execute df'));
    });

    test('factory selects MacosStorageDiagnosticsAdapter on macOS host', () {
      if (!Platform.isMacOS) return;
      final adapter = PlatformAdapterFactory.createStorageDiagnosticsAdapter();
      expect(adapter, isA<MacosStorageDiagnosticsAdapter>());
      expect(adapter.supportsAvailableSpaceQuery, isTrue);
    });
  });

  group('iOS storage & capability compatibility', () {
    test('DefaultStorageDiagnosticsAdapter reports unsupported on iOS',
        () async {
      const adapter = DefaultStorageDiagnosticsAdapter(platformId: 'ios');
      expect(adapter.supportsAvailableSpaceQuery, isFalse);
      final res = await adapter.getAvailableStorageBytes('/var/mobile');
      expect(res.isUnsupported, isTrue);
      expect(res.message, contains('ios'));
    });

    test('UnsupportedBackgroundExecutionAdapter reports unsupported on iOS',
        () async {
      const adapter = UnsupportedBackgroundExecutionAdapter(platformId: 'ios');
      expect(adapter.isSupported, isFalse);
      expect(
        (await adapter.startForeground(title: 'T', message: 'M')).isUnsupported,
        isTrue,
      );
    });
  });

  group('NetworkUtils Apple virtual & physical interface filtering', () {
    test('excludes known Apple virtual/peer-to-peer interfaces', () {
      for (final name in [
        'awdl0',
        'llw0',
        'anpi0',
        'anpi1',
        'bridge0',
        'bridge100',
        'utun0',
        'utun3',
      ]) {
        expect(
          NetworkUtils.isExcludedInterface(name),
          isTrue,
          reason: 'Expected Apple virtual interface "$name" to be excluded',
        );
      }
    });

    test('preserves legitimate Apple, Windows, Linux, and Android interfaces',
        () {
      for (final name in [
        'en0',
        'en1',
        'wlan0',
        'wlp3s0',
        'Wi-Fi',
        'Wi-Fi 2',
        'Ethernet',
        'enp0s3',
      ]) {
        expect(
          NetworkUtils.isExcludedInterface(name),
          isFalse,
          reason: 'Expected physical interface "$name" NOT to be excluded',
        );
      }
    });

    test('selects en0 over awdl0, llw0, anpi0, bridge0, and utun3', () async {
      NetworkUtils.customInterfaces = [
        _FakeNetworkInterface('awdl0', [InternetAddress('192.168.10.5')]),
        _FakeNetworkInterface('llw0', [InternetAddress('192.168.10.6')]),
        _FakeNetworkInterface('anpi0', [InternetAddress('169.254.1.1')]),
        _FakeNetworkInterface('bridge0', [InternetAddress('192.168.2.1')]),
        _FakeNetworkInterface('utun3', [InternetAddress('10.8.0.5')]),
        _FakeNetworkInterface('en0', [InternetAddress('192.168.1.42')]),
      ];

      expect(await NetworkUtils.getAllLocalIpAddresses(), ['192.168.1.42']);
      expect(await NetworkUtils.getLocalIpAddress(), '192.168.1.42');
    });
  });
}
