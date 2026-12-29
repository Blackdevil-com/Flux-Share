import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/models/connected_receiver.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/protocol/protocol_constants.dart';
import 'package:fluxshare/services/device_identity_service.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  group('DeviceIdentityService helpers', () {
    test('identifies null, empty, whitespace, and generic placeholder names',
        () {
      for (final name in [
        null,
        '',
        '   ',
        'Flux Share',
        'FluxShare',
        'FluxShare Device',
        'fluxshare device',
        'Receiver',
        'Unknown',
        'Unknown Device',
      ]) {
        expect(
          DeviceIdentityService.isGenericDefaultName(name),
          isTrue,
          reason: 'Expected "$name" to be treated as generic/empty',
        );
      }

      for (final real in [
        'Pixel 8',
        'Bharath-PC',
        'MacBook Pro',
        'Ubuntu-24'
      ]) {
        expect(
          DeviceIdentityService.isGenericDefaultName(real),
          isFalse,
          reason: 'Expected "$real" to be treated as a real device name',
        );
      }
    });

    test('mergeDeviceName preserves valid existing names over generic updates',
        () {
      expect(
        DeviceIdentityService.mergeDeviceName(
          incoming: 'Receiver',
          existing: 'Pixel 8',
        ),
        'Pixel 8',
      );
      expect(
        DeviceIdentityService.mergeDeviceName(
          incoming: 'Flux Share',
          existing: 'Bharath-Laptop',
        ),
        'Bharath-Laptop',
      );
      expect(
        DeviceIdentityService.mergeDeviceName(
          incoming: '   ',
          existing: 'MacBook Pro',
        ),
        'MacBook Pro',
      );
      expect(
        DeviceIdentityService.mergeDeviceName(
          incoming: 'Samsung S24',
          existing: 'FluxShare Device',
        ),
        'Samsung S24',
      );
      expect(
        DeviceIdentityService.mergeDeviceName(
          incoming: 'Renamed Phone',
          existing: 'Old Phone',
        ),
        'Renamed Phone',
      );
      expect(
        DeviceIdentityService.mergeDeviceName(
          incoming: null,
          existing: null,
          fallback: 'Receiver',
        ),
        'Receiver',
      );
    });

    test('formatAndroidName avoids duplicating manufacturer prefix', () {
      expect(
        DeviceIdentityService.formatAndroidName('Samsung', 'Samsung SM-S918B'),
        'Samsung SM-S918B',
      );
      expect(
        DeviceIdentityService.formatAndroidName('Google', 'Pixel 8'),
        'Google Pixel 8',
      );
      expect(
        DeviceIdentityService.formatAndroidName('', 'SM-A546E'),
        'SM-A546E',
      );
      expect(DeviceIdentityService.formatAndroidName('', ''), '');
    });

    test('resolveLocalDeviceName falls back cleanly without throwing',
        () async {
      final name = await DeviceIdentityService.resolveLocalDeviceName();
      expect(name.trim(), isNotEmpty);
      expect(DeviceIdentityService.isGenericDefaultName(name), isFalse);
    });
  });

  group('LocalServer receiver identity registration', () {
    late LocalServer server;
    late int port;

    setUp(() async {
      server = LocalServer();
      server.clearReceivers(notify: false);
      port = await server.start(preferredPort: 0);
    });

    tearDown(() async {
      server.clearReceivers(notify: false);
      await server.stop();
    });

    test('preserves real names, deduplicates peerId, and propagates updates',
        () async {
      final channel1 =
          WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:$port/ws'));
      final channel2 =
          WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:$port/ws'));
      await channel1.ready;
      await channel2.ready;

      final streamSnapshots = <List<ConnectedReceiver>>[];
      final sub = server.connectedReceiversStream.listen(streamSnapshots.add);

      try {
        // Receiver 1 joins with real Android name
        channel1.sink.add(jsonEncode({
          'type': WsEventTypes.receiverJoined,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_android_1',
          'deviceName': 'Google Pixel 8',
          'platform': 'android',
        }));

        // Receiver 1 sends RECEIVER_READY with generic default — must NOT overwrite!
        channel1.sink.add(jsonEncode({
          'type': WsEventTypes.receiverReady,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_android_1',
          'deviceName': 'Receiver',
        }));

        // Receiver 1 sends duplicate RECEIVER_JOINED with 'Flux Share' — must NOT overwrite!
        channel1.sink.add(jsonEncode({
          'type': WsEventTypes.receiverJoined,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_android_1',
          'deviceName': 'Flux Share',
          'platform': 'android',
        }));

        // Receiver 2 joins with distinct Windows name
        channel2.sink.add(jsonEncode({
          'type': WsEventTypes.receiverJoined,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_win_2',
          'deviceName': 'BHARATH-TUF',
          'platform': 'windows',
        }));

        // Receiver 2 updates to a new valid name
        channel2.sink.add(jsonEncode({
          'type': WsEventTypes.receiverReady,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_win_2',
          'deviceName': 'BHARATH-WORKSTATION',
        }));

        await Future<void>.delayed(const Duration(milliseconds: 250));

        expect(server.connectedReceivers.length, 2);
        final r1 = server.connectedReceivers
            .firstWhere((r) => r.peerId == 'peer_android_1');
        final r2 = server.connectedReceivers
            .firstWhere((r) => r.peerId == 'peer_win_2');
        expect(r1.deviceName, 'Google Pixel 8');
        expect(r1.status, ReceiverStatus.connected);
        expect(r2.deviceName, 'BHARATH-WORKSTATION');
        expect(r2.status, ReceiverStatus.ready);
        expect(streamSnapshots, isNotEmpty);
        expect(
          streamSnapshots.last
              .firstWhere((r) => r.peerId == 'peer_win_2')
              .deviceName,
          'BHARATH-WORKSTATION',
        );
      } finally {
        await sub.cancel();
        await channel1.sink.close();
        await channel2.sink.close();
      }
    });
  });
}
