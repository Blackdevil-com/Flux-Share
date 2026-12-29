import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/network/network_utils.dart';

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

  group('NetworkUtils Windows & cross-platform interface selection', () {
    test(
        'selects Wi-Fi 2 (192.168.31.171) over VirtualBox Ethernet 3 (192.168.56.1)',
        () async {
      NetworkUtils.customInterfaces = [
        _FakeNetworkInterface('Ethernet 3', [InternetAddress('192.168.56.1')]),
        _FakeNetworkInterface(
          'Local Area Connection* 12',
          [InternetAddress('169.254.253.27')],
        ),
        _FakeNetworkInterface('Wi-Fi 2', [InternetAddress('192.168.31.171')]),
      ];

      final primary = await NetworkUtils.getLocalIpAddress();
      final all = await NetworkUtils.getAllLocalIpAddresses();
      expect(primary, '192.168.31.171');
      expect(all.first, '192.168.31.171');
      expect(all, contains('192.168.56.1'));
    });

    test('recognizes Wi-Fi naming variations with equal high score', () {
      for (final name in [
        'Wi-Fi',
        'Wi-Fi 2',
        'wi-fi',
        'WiFi',
        'Wireless Network Connection',
        'wlan0',
        'wlp3s0',
      ]) {
        expect(
          NetworkUtils.getInterfaceBaseScore(name),
          85,
          reason: 'Expected Wi-Fi base score 85 for "$name"',
        );
      }
    });

    test('excludes virtual, tunnel, VPN, and host-only adapter names', () {
      for (final name in [
        'vEthernet (Default Switch)',
        'vEthernet (WSL)',
        'VirtualBox Host-Only Network',
        'VMware Network Adapter VMnet8',
        'Hyper-V Virtual Ethernet Adapter',
        'Tailscale',
        'ZeroTier One',
        'WireGuard Tunnel',
        'Bluetooth Network Connection',
        'Local Area Connection* 11',
        'vboxnet0',
        'docker0',
        'tun0',
      ]) {
        expect(
          NetworkUtils.isExcludedInterface(name),
          isTrue,
          reason: 'Expected "$name" to be excluded',
        );
      }
    });

    test('selects physical Ethernet when no Wi-Fi adapter exists', () async {
      NetworkUtils.customInterfaces = [
        _FakeNetworkInterface('Ethernet 3', [InternetAddress('192.168.56.1')]),
        _FakeNetworkInterface(
          'vEthernet (WSL)',
          [InternetAddress('172.24.0.1')],
        ),
        _FakeNetworkInterface('Ethernet', [InternetAddress('192.168.1.50')]),
      ];

      expect(await NetworkUtils.getLocalIpAddress(), '192.168.1.50');
    });

    test('prefers hotspot over Wi-Fi and Wi-Fi over physical Ethernet',
        () async {
      NetworkUtils.customInterfaces = [
        _FakeNetworkInterface('Ethernet', [InternetAddress('192.168.1.20')]),
        _FakeNetworkInterface('Wi-Fi', [InternetAddress('192.168.1.21')]),
        _FakeNetworkInterface('ap0', [InternetAddress('192.168.43.1')]),
      ];

      final all = await NetworkUtils.getAllLocalIpAddresses();
      expect(all, ['192.168.43.1', '192.168.1.21', '192.168.1.20']);
    });

    test('returns null when no eligible interface exists', () async {
      NetworkUtils.customInterfaces = [
        _FakeNetworkInterface('Loopback', [InternetAddress('127.0.0.1')]),
        _FakeNetworkInterface(
          'Local Area Connection* 11',
          [InternetAddress('169.254.204.5')],
        ),
        _FakeNetworkInterface(
          'vEthernet (WSL)',
          [InternetAddress('172.24.0.1')],
        ),
      ];

      expect(await NetworkUtils.getLocalIpAddress(), isNull);
      expect(await NetworkUtils.getAllLocalIpAddresses(), isEmpty);
    });

    test(
        'getEligibleDiscoverySubnetPrefixes excludes virtual subnets and deduplicates',
        () async {
      final prefixes = await NetworkUtils.getEligibleDiscoverySubnetPrefixes(
        candidateIps: [
          '192.168.31.171',
          '192.168.31.200',
          '192.168.56.1',
          '192.168.1.44',
          '10.0.0.5',
        ],
        maxSubnets: 2,
      );

      expect(prefixes, ['192.168.31', '192.168.1']);
    });

    test(
        'getEligibleDiscoverySubnetPrefixes falls back only if virtual is sole subnet',
        () async {
      final prefixes = await NetworkUtils.getEligibleDiscoverySubnetPrefixes(
        candidateIps: ['192.168.56.1'],
        maxSubnets: 2,
      );

      expect(prefixes, ['192.168.56']);
    });

    test(
        'live Windows check avoids VirtualBox 192.168.56.1 when Wi-Fi is active',
        () async {
      if (!Platform.isWindows) return;
      final selected = await NetworkUtils.getLocalIpAddress();
      if (selected != null) {
        final all = await NetworkUtils.getAllLocalIpAddresses();
        final hasNonVirtual = all.any(
          (ip) =>
              NetworkUtils.isPrivateIp(ip) &&
              !NetworkUtils.isLikelyVirtualSubnet(ip),
        );
        if (hasNonVirtual) {
          expect(NetworkUtils.isLikelyVirtualSubnet(selected), isFalse);
        }
      }
    });
  });
}
