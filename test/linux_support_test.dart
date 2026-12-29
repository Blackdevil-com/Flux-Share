import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/network/network_utils.dart';
import 'package:fluxshare/platform/linux_storage_diagnostics_adapter.dart';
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

  group('LinuxStorageDiagnosticsAdapter', () {
    const sampleDfOutput = '''
Filesystem     1-blocks         Used    Available Capacity Mounted on
/dev/nvme0n1p2 500107862016 180000000000 295000000000  38% /
''';

    test('parseDfOutput parses total, used, and available bytes accurately',
        () {
      final parsed =
          LinuxStorageDiagnosticsAdapter.parseDfOutput(sampleDfOutput);
      expect(parsed, isNotNull);
      expect(parsed!.totalBytes, 500107862016);
      expect(parsed.usedBytes, 180000000000);
      expect(parsed.availableBytes, 295000000000);
    });

    test('parseDfOutput handles mount paths containing spaces', () {
      const dfWithSpaces = '''
Filesystem 1-blocks Used Available Capacity Mounted on
/dev/sda1 200000000000 50000000000 150000000000 25% /media/user/My Drive
''';
      final parsed = LinuxStorageDiagnosticsAdapter.parseDfOutput(dfWithSpaces);
      expect(parsed, isNotNull);
      expect(parsed!.totalBytes, 200000000000);
      expect(parsed.availableBytes, 150000000000);
    });

    test('parseDfOutput rejects malformed, truncated, or negative output', () {
      expect(LinuxStorageDiagnosticsAdapter.parseDfOutput(''), isNull);
      expect(
        LinuxStorageDiagnosticsAdapter.parseDfOutput('Filesystem 1-blocks'),
        isNull,
      );
      expect(
        LinuxStorageDiagnosticsAdapter.parseDfOutput(
          'Header\n/dev/sda1 bad used avail 50% /',
        ),
        isNull,
      );
      expect(
        LinuxStorageDiagnosticsAdapter.parseDfOutput(
          'Header\n/dev/sda1 100 10 -5 50% /',
        ),
        isNull,
      );
      expect(
        LinuxStorageDiagnosticsAdapter.parseDfOutput(
          'Header\n/dev/sda1 100 10',
        ),
        isNull,
      );
    });

    test('getAvailableStorageBytes returns supported bytes using df -B1 -P',
        () async {
      final adapter = LinuxStorageDiagnosticsAdapter(
        processRunner: (exe, args) async {
          expect(exe, 'df');
          expect(args, ['-B1', '-P', '/home/user/Downloads']);
          return ProcessResult(1, 0, sampleDfOutput, '');
        },
      );

      final result =
          await adapter.getAvailableStorageBytes('/home/user/Downloads');
      expect(result.isSupported, isTrue);
      expect(result.value, 295000000000);
    });

    test('returns failed on empty path without invoking process', () async {
      final adapter = LinuxStorageDiagnosticsAdapter(
        processRunner: (exe, args) async {
          fail('Should not invoke df for an empty path');
        },
      );

      final result = await adapter.getAvailableStorageBytes('   ');
      expect(result.isFailed, isTrue);
    });

    test('returns failed on non-zero exit code, bad output, or missing df',
        () async {
      final nonZero = LinuxStorageDiagnosticsAdapter(
        processRunner: (exe, args) async =>
            ProcessResult(2, 1, '', 'df: /missing: No such file or directory'),
      );
      final r1 = await nonZero.getAvailableStorageBytes('/missing');
      expect(r1.isFailed, isTrue);
      expect(r1.message, contains('No such file or directory'));

      final badOut = LinuxStorageDiagnosticsAdapter(
        processRunner: (exe, args) async =>
            ProcessResult(3, 0, 'garbage output', ''),
      );
      expect((await badOut.getAvailableStorageBytes('/tmp')).isFailed, isTrue);

      final missingExe = LinuxStorageDiagnosticsAdapter(
        processRunner: (exe, args) async => throw const ProcessException(
            'df', ['-B1', '-P', '/tmp'], 'No such file'),
      );
      final r3 = await missingExe.getAvailableStorageBytes('/tmp');
      expect(r3.isFailed, isTrue);
      expect(r3.message, contains('Failed to execute df'));
    });

    test('factory selects LinuxStorageDiagnosticsAdapter on Linux host', () {
      if (!Platform.isLinux) return;
      final adapter = PlatformAdapterFactory.createStorageDiagnosticsAdapter();
      expect(adapter, isA<LinuxStorageDiagnosticsAdapter>());
      expect(adapter.supportsAvailableSpaceQuery, isTrue);
    });

    test('live Linux df query returns positive free space on Linux host',
        () async {
      if (!Platform.isLinux) return;
      final adapter = LinuxStorageDiagnosticsAdapter();
      final result =
          await adapter.getAvailableStorageBytes(Directory.current.path);
      expect(result.isSupported, isTrue);
      expect(result.value, isNotNull);
      expect(result.value!, greaterThan(0));
    });
  });

  group('NetworkUtils Linux virtual and physical interface handling', () {
    test('excludes common Linux virtual, bridge, container, and VPN adapters',
        () {
      for (final name in [
        'wg0',
        'wg1',
        'br-a1b2c3d4e5f6',
        'docker0',
        'veth1234abcd',
        'virbr0',
        'cni0',
        'flannel.1',
        'lxcbr0',
        'lxdbr0',
        'tun0',
        'tap0',
        'vboxnet0',
        'tailscale0',
        'zt0',
      ]) {
        expect(
          NetworkUtils.isExcludedInterface(name),
          isTrue,
          reason: 'Expected Linux virtual interface "$name" to be excluded',
        );
      }
    });

    test('does not exclude physical Linux Wi-Fi and Ethernet interfaces', () {
      for (final name in ['wlp3s0', 'wlan0', 'enp0s3', 'ens33', 'eth0']) {
        expect(
          NetworkUtils.isExcludedInterface(name),
          isFalse,
          reason: 'Expected physical interface "$name" NOT to be excluded',
        );
      }
    });

    test('selects wlp3s0 over docker0, br-*, wg0, and enp0s3', () async {
      NetworkUtils.customInterfaces = [
        _FakeNetworkInterface('docker0', [InternetAddress('172.17.0.1')]),
        _FakeNetworkInterface(
          'br-9876543210ab',
          [InternetAddress('172.18.0.1')],
        ),
        _FakeNetworkInterface('wg0', [InternetAddress('10.8.0.2')]),
        _FakeNetworkInterface('enp0s3', [InternetAddress('192.168.1.20')]),
        _FakeNetworkInterface('wlp3s0', [InternetAddress('192.168.1.21')]),
      ];

      final all = await NetworkUtils.getAllLocalIpAddresses();
      expect(all, ['192.168.1.21', '192.168.1.20']);
      expect(await NetworkUtils.getLocalIpAddress(), '192.168.1.21');
    });
  });
}
