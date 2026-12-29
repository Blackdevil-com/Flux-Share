import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/discovery/discovery_packet.dart';
import 'package:fluxshare/models/connected_receiver.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/protocol/protocol_constants.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  group('Protocol version helpers', () {
    test('defaults missing protocolVersion to 1 for legacy compatibility', () {
      expect(parseProtocolVersion(null), kProtocolVersion);
      expect(isSupportedProtocolVersion(null), isTrue);
    });

    test('accepts explicit supported version 1', () {
      expect(parseProtocolVersion(1), 1);
      expect(parseProtocolVersion(1.0), 1);
      expect(isSupportedProtocolVersion(1), isTrue);
    });

    test('rejects explicit unsupported or malformed versions', () {
      for (final raw in [0, -1, 2, 99, 1.5, '1', 'v2', <String, dynamic>{}]) {
        expect(
          isSupportedProtocolVersion(raw),
          isFalse,
          reason: 'Expected protocolVersion=$raw to be rejected',
        );
      }
    });
  });

  group('DiscoveryPacket versioning & validation', () {
    test('decodes legacy packet without protocolVersion as version 1', () {
      final legacy = jsonEncode({
        'action': DiscoveryActions.roomFound,
        'pin': '123456',
        'ip': '192.168.31.171',
        'port': 8080,
      });

      final decoded = DiscoveryPacket.tryDecode(legacy);
      expect(decoded, isNotNull);
      expect(decoded!.protocolVersion, 1);
      expect(decoded.action, DiscoveryActions.roomFound);
      expect(decoded.pin, '123456');
    });

    test('encodes protocolVersion 1 on outbound packets', () {
      final packet = DiscoveryPacket(
        action: DiscoveryActions.peerAnnounce,
        peerId: 'p1',
        platform: 'windows',
      );
      final map = jsonDecode(packet.encode()) as Map<String, dynamic>;
      expect(map['protocolVersion'], 1);
      expect(map['action'], DiscoveryActions.peerAnnounce);
    });

    test('rejects unsupported protocolVersion and malformed JSON', () {
      expect(
        DiscoveryPacket.tryDecode(jsonEncode({
          'protocolVersion': 2,
          'action': DiscoveryActions.discoverRoom,
          'pin': '123456',
        })),
        isNull,
      );
      expect(
        DiscoveryPacket.tryDecode(jsonEncode({
          'protocolVersion': 'bad',
          'action': DiscoveryActions.discoverRoom,
        })),
        isNull,
      );
      expect(DiscoveryPacket.tryDecode('not-json'), isNull);
      expect(DiscoveryPacket.tryDecode('[1, 2, 3]'), isNull);
    });
  });

  group('LocalServer HTTP & WebSocket protocol standardization', () {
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

    test('GET /health includes protocolVersion 1', () async {
      final client = HttpClient();
      try {
        final req =
            await client.getUrl(Uri.parse('http://127.0.0.1:$port/health'));
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        final body = await res.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        expect(json['protocolVersion'], kProtocolVersion);
      } finally {
        client.close();
      }
    });

    test('handles HEARTBEAT, version mismatch, malformed JSON, and duplicates',
        () async {
      final channel =
          WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:$port/ws'));
      await channel.ready;

      final responses = <Map<String, dynamic>>[];
      final sub = channel.stream.listen((raw) {
        responses.add(jsonDecode(raw as String) as Map<String, dynamic>);
      });

      try {
        // 1. Version mismatch returns PROTOCOL_ERROR
        channel.sink.add(jsonEncode({
          'type': WsEventTypes.heartbeat,
          'protocolVersion': 2,
        }));

        // 2. Malformed JSON returns PROTOCOL_ERROR
        channel.sink.add('{not valid json');

        // 3. HEARTBEAT (legacy missing version) returns HEARTBEAT_ACK
        channel.sink.add(jsonEncode({'type': WsEventTypes.heartbeat}));

        // 4. PEER_JOIN + duplicate RECEIVER_JOINED keep a single receiver record
        channel.sink.add(jsonEncode({
          'type': WsEventTypes.peerJoin,
          'peerId': 'peer_dup_1',
        }));
        channel.sink.add(jsonEncode({
          'type': WsEventTypes.receiverJoined,
          'peerId': 'peer_dup_1',
          'deviceName': 'WinPC',
          'platform': 'windows',
        }));
        channel.sink.add(jsonEncode({
          'type': WsEventTypes.receiverJoined,
          'peerId': 'peer_dup_1',
          'deviceName': 'WinPC',
          'platform': 'windows',
        }));

        // 5. Unknown event does not crash server
        channel.sink.add(jsonEncode({
          'type': 'FUTURE_UNKNOWN_EVENT',
          'protocolVersion': 1,
        }));

        // 6. RECEIVER_FAILED reads canonical errorMessage
        channel.sink.add(jsonEncode({
          'type': WsEventTypes.receiverFailed,
          'peerId': 'peer_dup_1',
          'errorMessage': 'disk full',
        }));

        await Future<void>.delayed(const Duration(milliseconds: 250));

        expect(
          responses.any((m) =>
              m['type'] == WsEventTypes.protocolError &&
              m['code'] == ProtocolErrorCodes.versionMismatch),
          isTrue,
        );
        expect(
          responses.any((m) =>
              m['type'] == WsEventTypes.protocolError &&
              m['code'] == ProtocolErrorCodes.malformedMessage),
          isTrue,
        );
        expect(
          responses.any((m) =>
              m['type'] == WsEventTypes.heartbeatAck &&
              m['protocolVersion'] == kProtocolVersion),
          isTrue,
        );

        final matching = server.connectedReceivers
            .where((r) => r.peerId == 'peer_dup_1')
            .toList();
        expect(matching.length, 1);
        expect(matching.first.status, ReceiverStatus.failed);
        expect(matching.first.errorMessage, 'disk full');
      } finally {
        await sub.cancel();
        await channel.sink.close();
      }
    });
  });
}
