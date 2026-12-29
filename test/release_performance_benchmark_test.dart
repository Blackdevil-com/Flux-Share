import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxshare/file/chunk_persistence_manager.dart';
import 'package:fluxshare/models/chunk.dart';
import 'package:fluxshare/models/manifest.dart';
import 'package:fluxshare/models/peer.dart';
import 'package:fluxshare/models/transfer.dart';
import 'package:fluxshare/network/local_server.dart';
import 'package:fluxshare/peer/peer_manager.dart';
import 'package:fluxshare/scheduler/chunk_scheduler.dart';
import 'package:fluxshare/scheduler/round_robin_scheduler.dart';
import 'package:fluxshare/scheduler/ucb1_adaptive_scheduler.dart';
import 'package:fluxshare/transfer/transfer_engine.dart';

class _BenchmarkRunResult {
  final String configName;
  final String profileName;
  final int peerCount;
  final int fileSizeBytes;
  final int durationMs;
  final double throughputMbPerSec;
  final Map<String, int> chunkDistribution;
  final bool sha256Verified;
  final bool success;

  const _BenchmarkRunResult({
    required this.configName,
    required this.profileName,
    required this.peerCount,
    required this.fileSizeBytes,
    required this.durationMs,
    required this.throughputMbPerSec,
    required this.chunkDistribution,
    required this.sha256Verified,
    required this.success,
  });
}

Uint8List _generateSeededBytes(int length, int seed) {
  final rng = Random(seed);
  final data = Uint8List(length);
  for (int i = 0; i < length; i++) {
    data[i] = rng.nextInt(256);
  }
  return data;
}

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
    fileName: 'bench_$fileId.bin',
    fileSize: bytes.length,
    fileSha256: sha256.convert(bytes).toString(),
    chunkSize: chunkSize,
    chunkCount: chunks.length,
    mimeType: 'application/octet-stream',
    chunks: chunks,
  );
}

Future<List<HttpServer>> _startLoopbackPeers({
  required Manifest manifest,
  required Uint8List payload,
  required List<int> delayMsPerPeer,
}) async {
  final servers = <HttpServer>[];
  for (final delayMs in delayMsPerPeer) {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final segments = req.uri.pathSegments;
      if (segments.length == 4 &&
          segments[0] == 'file' &&
          segments[1] == manifest.fileId &&
          segments[2] == 'chunk') {
        final cid = int.tryParse(segments[3]);
        if (cid != null && cid >= 0 && cid < manifest.chunkCount) {
          if (delayMs > 0) {
            await Future<void>.delayed(Duration(milliseconds: delayMs));
          }
          final meta = manifest.chunks[cid];
          req.response.statusCode = HttpStatus.ok;
          req.response
              .add(payload.sublist(meta.offset, meta.offset + meta.length));
          await req.response.close();
          return;
        }
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
    servers.add(server);
  }
  return servers;
}

Future<_BenchmarkRunResult> _runSingleTransfer({
  required String configName,
  required String profileName,
  required Manifest manifest,
  required Uint8List payload,
  required List<int> peerDelaysMs,
  required ChunkScheduler Function() schedulerFactory,
  required Directory tempDir,
  required int runIndex,
  int concurrentWorkers = 4,
}) async {
  final servers = await _startLoopbackPeers(
    manifest: manifest,
    payload: payload,
    delayMsPerPeer: peerDelaysMs,
  );
  final allChunks = Set<int>.from(List.generate(manifest.chunkCount, (i) => i));
  final peers = <PeerInfo>[];
  for (int i = 0; i < servers.length; i++) {
    peers.add(PeerInfo(
      peerId: 'peer_$i',
      deviceName: 'Loopback Peer $i',
      platform: 'windows',
      ip: '127.0.0.1',
      httpPort: servers[i].port,
      webSocketPort: servers[i].port,
      availableChunks: Set<int>.from(allChunks),
    ));
  }

  final dest = File(
    '${tempDir.path}/${configName}_${profileName}_r$runIndex.bin',
  );
  final engine = TransferEngine(
    manifest: manifest,
    destinationFile: dest,
    swarmPeers: peers,
    localServer: LocalServer(),
    localPeerId: 'bench_rx',
    coordinatorPeerId: 'peer_0',
    concurrentWorkers: concurrentWorkers,
    scheduler: schedulerFactory(),
    notifyCompletionOnFinish: false,
  );

  final sw = Stopwatch()..start();
  bool ok = false;
  bool hashOk = false;
  try {
    ok = await engine.start().timeout(const Duration(seconds: 30));
    sw.stop();
    if (ok && await dest.exists()) {
      final actualHash = sha256.convert(await dest.readAsBytes()).toString();
      hashOk = actualHash == manifest.fileSha256;
    }
    final sec = max(sw.elapsedMicroseconds / 1000000.0, 1e-6);
    final mbps = (manifest.fileSize / (1024 * 1024)) / sec;
    return _BenchmarkRunResult(
      configName: configName,
      profileName: profileName,
      peerCount: peers.length,
      fileSizeBytes: manifest.fileSize,
      durationMs: sw.elapsedMilliseconds,
      throughputMbPerSec: mbps,
      chunkDistribution: Map<String, int>.from(engine.peerChunkContributions),
      sha256Verified: hashOk,
      success: ok && engine.status == TransferStatus.completed && hashOk,
    );
  } finally {
    await engine.dispose();
    for (final s in servers) {
      await s.close(force: true);
    }
  }
}

double _median(List<double> values) {
  final sorted = List<double>.of(values)..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2.0;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fluxshare_rel_bench_');
    ChunkPersistenceManager().setCustomDirectory(tempDir);
    PeerManager().clear();
  });

  tearDown(() async {
    PeerManager().clear();
    if (await tempDir.exists()) {
      for (int attempt = 0; attempt < 3; attempt++) {
        try {
          await tempDir.delete(recursive: true);
          break;
        } on PathAccessException {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }
  });

  group('Phase 15 real TransferEngine loopback benchmarks', () {
    test('deterministic seeded generator and chunk accounting are exact',
        () async {
      final a = _generateSeededBytes(65536, 42);
      final b = _generateSeededBytes(65536, 42);
      expect(a, equals(b));

      final manifest = _buildManifest('acct_1', a, 16384); // 4 chunks
      final res = await _runSingleTransfer(
        configName: 'RoundRobin',
        profileName: 'balanced_2p',
        manifest: manifest,
        payload: a,
        peerDelaysMs: const [5, 5],
        schedulerFactory: () => RoundRobinScheduler(),
        tempDir: tempDir,
        runIndex: 0,
      );

      expect(res.success, isTrue);
      expect(res.sha256Verified, isTrue);
      final totalChunks =
          res.chunkDistribution.values.fold<int>(0, (sum, c) => sum + c);
      expect(totalChunks, manifest.chunkCount);
      expect(res.throughputMbPerSec, greaterThan(0.0));
    });

    test(
        'compares RoundRobin vs Stationary-UCB1 vs Discounted-UCB1 across balanced and straggler profiles (5 reps)',
        () async {
      const fileSize = 4 * 1024 * 1024; // 4 MB routine CI benchmark payload
      const chunkSize = 256 * 1024; // 16 chunks
      const reps = 5;
      final payload = _generateSeededBytes(fileSize, 20261229);
      final manifest = _buildManifest('bench_4mb', payload, chunkSize);

      final configs = <String, ChunkScheduler Function()>{
        'RoundRobin': () => RoundRobinScheduler(),
        'UCB1_Stationary': () => UCB1AdaptiveScheduler(
              discountFactor: 1.0,
              useAdaptiveNormalization: false,
            ),
        'UCB1_Discounted': () => UCB1AdaptiveScheduler(),
      };
      final profiles = <String, List<int>>{
        'balanced_3p': const [8, 8, 8],
        'straggler_3p': const [4, 4, 45],
        'uneven_5p': const [3, 6, 12, 20, 40],
      };

      // Warm-up run (excluded from reported statistics)
      await _runSingleTransfer(
        configName: 'warmup',
        profileName: 'warmup',
        manifest: manifest,
        payload: payload,
        peerDelaysMs: const [4, 4],
        schedulerFactory: () => RoundRobinScheduler(),
        tempDir: tempDir,
        runIndex: -1,
      );

      for (final profileEntry in profiles.entries) {
        for (final cfgEntry in configs.entries) {
          final runs = <_BenchmarkRunResult>[];
          for (int r = 0; r < reps; r++) {
            final res = await _runSingleTransfer(
              configName: cfgEntry.key,
              profileName: profileEntry.key,
              manifest: manifest,
              payload: payload,
              peerDelaysMs: profileEntry.value,
              schedulerFactory: cfgEntry.value,
              tempDir: tempDir,
              runIndex: r,
            );
            expect(res.success, isTrue,
                reason: '${cfgEntry.key}/${profileEntry.key} run $r failed');
            expect(res.sha256Verified, isTrue);
            runs.add(res);
          }

          final throughputs = runs.map((x) => x.throughputMbPerSec).toList();
          final durations = runs.map((x) => x.durationMs.toDouble()).toList();
          // ignore: avoid_print
          print(
            '[BENCH] profile=${profileEntry.key} config=${cfgEntry.key} '
            'peers=${profileEntry.value.length} size=4MB reps=$reps '
            'medianMs=${_median(durations).toStringAsFixed(1)} '
            'minMs=${durations.reduce(min).toStringAsFixed(0)} '
            'maxMs=${durations.reduce(max).toStringAsFixed(0)} '
            'medianMBs=${_median(throughputs).toStringAsFixed(2)}',
          );
        }
      }
    });
  });
}
