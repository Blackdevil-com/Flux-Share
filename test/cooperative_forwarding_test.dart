import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/chunk_manager.dart';
import 'package:fluxshare/models/chunk.dart';
import 'package:fluxshare/models/manifest.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/network/websocket_service.dart';
import 'package:fluxshare/peer/peer_manager.dart';
import 'package:fluxshare/protocol/protocol_constants.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/transfer/chunk_downloader.dart';
import 'package:fluxshare/transfer/reservation_manager.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

Manifest _buildManifest(String fileId, Uint8List bytes, int chunkSize) {
  final chunks = <ChunkMeta>[];
  int offset = 0;
  int id = 0;
  while (offset < bytes.length) {
    final len = (offset + chunkSize <= bytes.length)
        ? chunkSize
        : bytes.length - offset;
    final slice = bytes.sublist(offset, offset + len);
    chunks.add(ChunkMeta(
      chunkId: id,
      offset: offset,
      length: len,
      sha256: sha256.convert(slice).toString(),
    ));
    offset += len;
    id++;
  }
  return Manifest(
    fileId: fileId,
    fileName: 'coop_test.bin',
    fileSize: bytes.length,
    fileSha256: sha256.convert(bytes).toString(),
    chunkSize: chunkSize,
    chunkCount: chunks.length,
    mimeType: 'application/octet-stream',
    chunks: chunks,
  );
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fluxshare_coop_test_');
    PeerManager().clear();
  });

  tearDown(() async {
    PeerManager().clear();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('TransferEngine CHUNK_AVAILABLE handling', () {
    test('validates sender, fileId, chunkId bounds, and handles duplicates',
        () async {
      final bytes = Uint8List.fromList(List.generate(64, (i) => i));
      final manifest = _buildManifest('file_coop_1', bytes, 16); // 4 chunks
      final peerA = PeerInfo(
        peerId: 'peer_a',
        deviceName: 'Peer A',
        platform: 'windows',
        ip: '127.0.0.1',
        httpPort: 8081,
        webSocketPort: 8081,
        availableChunks: <int>{},
      );
      final host = PeerInfo(
        peerId: 'host_1',
        deviceName: 'Host',
        platform: 'android',
        ip: '127.0.0.1',
        httpPort: 8080,
        webSocketPort: 8080,
        availableChunks: {0, 1, 2, 3},
      );
      PeerManager().addOrUpdatePeer(peerA);

      final engine = TransferEngine(
        manifest: manifest,
        destinationFile: File('${tempDir.path}/out.bin'),
        swarmPeers: [host, peerA],
        localServer: LocalServer(),
        localPeerId: 'peer_b',
        coordinatorPeerId: 'host_1',
      );

      // Valid announcement updates swarmPeers and PeerManager
      engine.handleSwarmControlMessage({
        'type': WsEventTypes.chunkAvailable,
        'peerId': 'peer_a',
        'fileId': 'file_coop_1',
        'chunkId': 2,
      });
      expect(peerA.getAvailableChunksForFile('file_coop_1'), contains(2));
      expect(PeerManager().getPeer('peer_a')!.availableChunks, contains(2));

      // Duplicate announcement is idempotent
      engine.handleSwarmControlMessage({
        'type': WsEventTypes.chunkAvailable,
        'peerId': 'peer_a',
        'fileId': 'file_coop_1',
        'chunkId': 2,
      });
      expect(peerA.getAvailableChunksForFile('file_coop_1'), {2});

      // Ignored: self, wrong fileId, invalid chunkId
      for (final bad in [
        {
          'type': WsEventTypes.chunkAvailable,
          'peerId': 'peer_b',
          'fileId': 'file_coop_1',
          'chunkId': 0,
        },
        {
          'type': WsEventTypes.chunkAvailable,
          'peerId': 'peer_a',
          'fileId': 'other_file',
          'chunkId': 0,
        },
        {
          'type': WsEventTypes.chunkAvailable,
          'peerId': 'peer_a',
          'fileId': 'file_coop_1',
          'chunkId': -1,
        },
        {
          'type': WsEventTypes.chunkAvailable,
          'peerId': 'peer_a',
          'fileId': 'file_coop_1',
          'chunkId': 4,
        },
        {
          'type': WsEventTypes.chunkAvailable,
          'peerId': 'peer_a',
          'fileId': 'file_coop_1',
          'chunkId': 'not-an-int',
        },
        {
          'type': WsEventTypes.chunkAvailable,
          'peerId': 'peer_a',
          'fileId': 'file_coop_1',
          'chunkId': 1.5,
        },
      ]) {
        engine.handleSwarmControlMessage(bad);
      }
      expect(peerA.getAvailableChunksForFile('file_coop_1'), {2});

      // Scheduler sees Peer A holding chunk 2
      final scheduler = RoundRobinScheduler();
      final selected = scheduler.selectSource({2}, [peerA]);
      expect(selected?.peerId, 'peer_a');

      // Peer failure marks non-coordinator peer disconnected, preserves host
      engine.handleSwarmControlMessage({
        'type': WsEventTypes.receiverFailed,
        'peerId': 'peer_a',
      });
      engine.handleSwarmControlMessage({
        'type': WsEventTypes.receiverFailed,
        'peerId': 'host_1',
      });
      expect(peerA.connectionStatus, 'disconnected');
      expect(host.connectionStatus, isNot('disconnected'));

      // Reservation manager prevents duplicate concurrent download
      final res = ReservationManager();
      expect(res.tryReserve(2, 'w1'), isTrue);
      expect(res.tryReserve(2, 'w2'), isFalse);

      await engine.dispose();
    });
  });

  group('Real loopback cooperative forwarding (HOST -> A -> B)', () {
    test(
        'LocalServer relays CHUNK_AVAILABLE and Receiver B downloads verified chunk from Receiver A',
        () async {
      final payload = Uint8List.fromList(List.generate(4096, (i) => i % 251));
      final manifest =
          _buildManifest('file_relay_1', payload, 2048); // 2 chunks

      // Host server (acts as WebSocket relay hub)
      final hostServer = LocalServer();
      hostServer.clearReceivers(notify: false);
      final hostPort = await hostServer.start(preferredPort: 0);

      // Receiver A's local HTTP server holding verified chunk 0 on disk
      final receiverAFile = File('${tempDir.path}/receiver_a.bin');
      await receiverAFile.writeAsBytes(payload);
      final receiverAServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      receiverAServer.listen((req) async {
        if (req.uri.path == '/file/file_relay_1/chunk/0') {
          req.response.statusCode = HttpStatus.ok;
          req.response.add(payload.sublist(0, 2048));
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final wsA =
          WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:$hostPort/ws'));
      final wsB = WebSocketService();
      final connectedB = await wsB.connect(
        hostIp: '127.0.0.1',
        port: hostPort,
        localPeerId: 'peer_b',
      );
      expect(connectedB, isTrue);
      await wsA.ready;

      final peerAInfo = PeerInfo(
        peerId: 'peer_a',
        deviceName: 'Receiver A',
        platform: 'android',
        ip: '127.0.0.1',
        httpPort: receiverAServer.port,
        webSocketPort: receiverAServer.port,
        availableChunks: <int>{},
      );
      final destB = File('${tempDir.path}/receiver_b.bin');
      final engineB = TransferEngine(
        manifest: manifest,
        destinationFile: destB,
        swarmPeers: [peerAInfo],
        localServer: hostServer,
        webSocketService: wsB,
        localPeerId: 'peer_b',
        coordinatorPeerId: 'host_1',
      );

      final receivedRelays = <Map<String, dynamic>>[];
      final sub = wsB.messageStream.listen((msg) {
        receivedRelays.add(msg);
        engineB.handleSwarmControlMessage(msg);
      });

      try {
        // Receiver A joins and announces chunk 0 verified
        wsA.sink.add(jsonEncode({
          'type': WsEventTypes.receiverJoined,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_a',
          'deviceName': 'Receiver A',
          'platform': 'android',
        }));
        wsA.sink.add(jsonEncode({
          'type': WsEventTypes.chunkAvailable,
          'protocolVersion': kProtocolVersion,
          'peerId': 'peer_a',
          'fileId': 'file_relay_1',
          'chunkId': 0,
        }));

        await Future<void>.delayed(const Duration(milliseconds: 250));

        // Receiver B learned chunk 0 is available on Receiver A
        expect(
          receivedRelays.any((m) =>
              m['type'] == WsEventTypes.chunkAvailable &&
              m['peerId'] == 'peer_a' &&
              m['chunkId'] == 0),
          isTrue,
        );
        expect(
            peerAInfo.getAvailableChunksForFile('file_relay_1'), contains(0));

        // Receiver B selects Receiver A and downloads chunk 0 with SHA-256 check
        final writer =
            ChunkWriterSession(file: destB, totalSize: payload.length);
        await writer.open();
        final downloader = ChunkDownloader();
        final result = await downloader.downloadChunk(
          peer: peerAInfo,
          chunkMeta: manifest.chunks[0],
          writerSession: writer,
          fileId: manifest.fileId,
          localPeerId: 'peer_b',
        );
        await writer.close();
        downloader.close();

        expect(result.success, isTrue);
        expect(result.bytes, 2048);
        expect(result.peerId, 'peer_a');

        final written = await destB.readAsBytes();
        expect(
          sha256.convert(written.sublist(0, 2048)).toString(),
          manifest.chunks[0].sha256,
        );
      } finally {
        await sub.cancel();
        await engineB.dispose();
        wsB.disconnect();
        await wsA.sink.close();
        await receiverAServer.close(force: true);
        hostServer.clearReceivers(notify: false);
        await hostServer.stop();
      }
    });
  });
}
