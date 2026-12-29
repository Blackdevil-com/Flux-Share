import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/models/app_settings.dart';
import 'package:fluxshare/models/connected_receiver.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/network/websocket_service.dart';
import 'package:fluxshare/protocol/protocol_constants.dart';
import 'package:fluxshare/services/device_identity_service.dart';

void main() {
  group('Custom AppSettings device name propagation', () {
    late Directory tempDir;
    late File settingsFile;
    late LocalServer server;
    late int port;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fluxshare_custom_name_');
      settingsFile = File('${tempDir.path}/fluxshare_app_settings.json');
      AppSettings().resetForTesting(settingsFile: settingsFile);
      server = LocalServer();
      server.clearReceivers(notify: false);
      server.localDeviceName = 'FluxShare Device';
      port = await server.start(preferredPort: 0);
    });

    tearDown(() async {
      server.clearReceivers(notify: false);
      await server.stop();
      AppSettings().resetForTesting();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('1 & 2. Custom name "Ken" loads from disk and survives restart',
        () async {
      await settingsFile.writeAsString(
        jsonEncode({'deviceName': 'Ken'}),
        flush: true,
      );

      final settings = AppSettings();
      await settings.init();
      expect(settings.deviceName, 'Ken');

      // Simulate restart by resetting in-memory singleton state and reloading.
      settings.resetForTesting(settingsFile: settingsFile);
      expect(settings.deviceName, 'FluxShare Device');
      await settings.init();
      expect(settings.deviceName, 'Ken');
    });

    test(
        '3, 4 & 7. "Ken" is transmitted in RECEIVER_JOINED and RECEIVER_READY and displayed on host',
        () async {
      final settings = AppSettings();
      await settings.init();
      await settings.setDeviceName('Ken');

      final effectiveName = DeviceIdentityService.mergeDeviceName(
        incoming: settings.deviceName,
        existing: server.localDeviceName,
        fallback: server.localDeviceName,
      );
      server.localDeviceName = effectiveName;
      expect(effectiveName, 'Ken');

      final streamSnapshots = <List<ConnectedReceiver>>[];
      final sub = server.connectedReceiversStream.listen(streamSnapshots.add);
      final ws = WebSocketService();
      final connected = await ws.connect(
        hostIp: '127.0.0.1',
        port: port,
        localPeerId: 'peer_ken',
      );
      expect(connected, isTrue);

      try {
        ws.sendReceiverJoined(
          peerId: 'peer_ken',
          deviceName: effectiveName,
          platform: 'android',
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(server.connectedReceivers.single.deviceName, 'Ken');
        expect(
            server.connectedReceivers.single.status, ReceiverStatus.connected);

        ws.sendReceiverReady(
          peerId: 'peer_ken',
          deviceName: effectiveName,
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(server.connectedReceivers.single.deviceName, 'Ken');
        expect(server.connectedReceivers.single.status, ReceiverStatus.ready);
        expect(streamSnapshots.last.single.deviceName, 'Ken');

        // A subsequent generic RECEIVER_READY must NOT overwrite "Ken".
        ws.sendReceiverReady(
          peerId: 'peer_ken',
          deviceName: 'FluxShare Device',
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(server.connectedReceivers.single.deviceName, 'Ken');
      } finally {
        await sub.cancel();
        ws.dispose();
      }
    });

    test('5. OS fallback is skipped when custom name "Ken" is configured',
        () async {
      final settings = AppSettings();
      await settings.init();
      await settings.setDeviceName('Ken');

      // Exact startup guard used in lib/main.dart
      if (DeviceIdentityService.isGenericDefaultName(settings.deviceName)) {
        await settings.setDeviceName('Android-OS-Model');
      }
      expect(settings.deviceName, 'Ken');
    });

    test('6. Updating custom name propagates to LocalServer', () async {
      final settings = AppSettings();
      await settings.init();
      await settings.setDeviceName('Ken');

      server.localDeviceName = DeviceIdentityService.mergeDeviceName(
        incoming: settings.deviceName,
        existing: server.localDeviceName,
        fallback: server.localDeviceName,
      );
      expect(server.localDeviceName, 'Ken');
    });

    test('8. Generic fallback is used only when no valid custom name exists',
        () async {
      await settingsFile.writeAsString(
        jsonEncode({'deviceName': '   '}),
        flush: true,
      );

      final settings = AppSettings();
      await settings.init();
      expect(settings.deviceName, 'FluxShare Device');
      expect(
        DeviceIdentityService.isGenericDefaultName(settings.deviceName),
        isTrue,
      );

      final merged = DeviceIdentityService.mergeDeviceName(
        incoming: '',
        existing: '',
        fallback: 'FluxShare Device',
      );
      expect(merged, 'FluxShare Device');

      // Verify Protocol v1 compatibility constant untouched.
      expect(kProtocolVersion, 1);
    });
  });
}
