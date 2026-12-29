import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../models/manifest.dart';
import '../models/peer.dart';
import '../network/local_server.dart';
import '../peer/peer_manager.dart';

/// Result of validating a received or replicated [Manifest].
class ManifestValidationResult {
  final bool isValid;
  final String? error;

  const ManifestValidationResult._({required this.isValid, this.error});

  const ManifestValidationResult.valid() : this._(isValid: true);
  const ManifestValidationResult.invalid(String reason)
      : this._(isValid: false, error: reason);
}

/// Replicates, validates, and synchronizes file manifests and per-peer chunk
/// availability across surviving peers using existing Protocol v1 HTTP endpoints:
/// - `GET /file/<fileId>/manifest`
/// - `GET /peer` (already returns `availableChunksByFile` & `availableChunks`)
///
/// Requires zero changes to Protocol v1 message schemas or `LocalServer` routes.
class ManifestReplicationService {
  final http.Client? _injectedClient;
  final Duration requestTimeout;

  ManifestReplicationService({
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 5),
  }) : _injectedClient = client;

  /// Validates structural integrity of [manifest] before accepting or serving it.
  static ManifestValidationResult validateManifest(Manifest manifest) {
    if (manifest.fileId.trim().isEmpty) {
      return const ManifestValidationResult.invalid('Manifest fileId is empty');
    }
    if (manifest.fileName.trim().isEmpty) {
      return const ManifestValidationResult.invalid(
        'Manifest fileName is empty',
      );
    }
    if (manifest.fileSize < 0) {
      return const ManifestValidationResult.invalid(
        'Manifest fileSize is negative',
      );
    }
    if (manifest.chunkSize <= 0) {
      return const ManifestValidationResult.invalid(
        'Manifest chunkSize must be positive',
      );
    }
    if (manifest.fileSha256.trim().isEmpty) {
      return const ManifestValidationResult.invalid(
        'Manifest fileSha256 is empty',
      );
    }
    if (manifest.chunkCount != manifest.chunks.length) {
      return ManifestValidationResult.invalid(
        'Manifest chunkCount (${manifest.chunkCount}) does not match chunks length (${manifest.chunks.length})',
      );
    }

    int expectedOffset = 0;
    final seenIds = <int>{};
    for (final chunk in manifest.chunks) {
      if (chunk.chunkId < 0 || chunk.chunkId >= manifest.chunkCount) {
        return ManifestValidationResult.invalid(
          'Chunk ID ${chunk.chunkId} out of bounds [0, ${manifest.chunkCount})',
        );
      }
      if (!seenIds.add(chunk.chunkId)) {
        return ManifestValidationResult.invalid(
          'Duplicate chunk ID ${chunk.chunkId} in manifest',
        );
      }
      if (chunk.offset != expectedOffset) {
        return ManifestValidationResult.invalid(
          'Non-contiguous chunk offset for chunk ${chunk.chunkId}: expected $expectedOffset, got ${chunk.offset}',
        );
      }
      if (chunk.length <= 0 && manifest.fileSize > 0) {
        return ManifestValidationResult.invalid(
          'Chunk ${chunk.chunkId} has non-positive length ${chunk.length}',
        );
      }
      if (chunk.sha256.trim().isEmpty) {
        return ManifestValidationResult.invalid(
          'Chunk ${chunk.chunkId} is missing SHA-256 hash',
        );
      }
      expectedOffset += chunk.length;
    }

    if (expectedOffset != manifest.fileSize) {
      return ManifestValidationResult.invalid(
        'Sum of chunk lengths ($expectedOffset) does not match fileSize (${manifest.fileSize})',
      );
    }

    return const ManifestValidationResult.valid();
  }

  /// Returns `true` when [incoming] describes the exact same immutable file as
  /// [existing] (rejects stale or incompatible manifest replacements).
  static bool areManifestsCompatible(Manifest existing, Manifest incoming) {
    return existing.fileId == incoming.fileId &&
        existing.fileSize == incoming.fileSize &&
        existing.chunkSize == incoming.chunkSize &&
        existing.chunkCount == incoming.chunkCount &&
        existing.fileSha256.toLowerCase() == incoming.fileSha256.toLowerCase();
  }

  /// Fetches and validates a manifest from a surviving [peer] over HTTP.
  ///
  /// When [expectedManifest] is supplied, incompatible or stale manifests are
  /// rejected and `null` is returned.
  Future<Manifest?> fetchManifestFromPeer({
    required PeerInfo peer,
    required String fileId,
    Manifest? expectedManifest,
  }) async {
    if (peer.connectionStatus == 'disconnected') return null;

    final client = _injectedClient ?? http.Client();
    final ownsClient = _injectedClient == null;
    try {
      final encodedId = Uri.encodeComponent(fileId);
      final uri = Uri.parse(
          'http://${peer.ip}:${peer.httpPort}/file/$encodedId/manifest');
      final response = await client.get(uri).timeout(requestTimeout);
      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      final candidate = Manifest.fromJson(decoded);

      final validation = validateManifest(candidate);
      if (!validation.isValid) return null;

      if (expectedManifest != null &&
          !areManifestsCompatible(expectedManifest, candidate)) {
        return null;
      }
      return candidate;
    } catch (_) {
      return null;
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }

  /// Validates and replicates [manifest] and its backing [localFile] onto
  /// [server] so late-joining receivers can fetch both the manifest and verified
  /// chunks from this peer even after the original host disconnects.
  bool replicateToLocalServer({
    required LocalServer server,
    required Manifest manifest,
    required File localFile,
    required String batchId,
  }) {
    final validation = validateManifest(manifest);
    if (!validation.isValid) return false;

    final existing = server.currentManifest;
    if (existing != null &&
        existing.fileId == manifest.fileId &&
        !areManifestsCompatible(existing, manifest)) {
      return false;
    }

    server.replaceBatchManifests(
      batchId,
      [(manifest: manifest, file: localFile)],
    );
    return true;
  }

  /// Queries a peer's existing `GET /peer` endpoint to synchronize chunks
  /// verified before a late receiver joined (preventing missed `CHUNK_AVAILABLE`
  /// broadcasts). Returns the validated set of available chunk IDs for
  /// [manifest.fileId], or `null` if the peer could not be reached.
  Future<Set<int>?> syncPeerChunkAvailability({
    required PeerInfo peer,
    required Manifest manifest,
  }) async {
    if (peer.connectionStatus == 'disconnected') return null;

    final client = _injectedClient ?? http.Client();
    final ownsClient = _injectedClient == null;
    try {
      final uri = Uri.parse('http://${peer.ip}:${peer.httpPort}/peer');
      final response = await client.get(uri).timeout(requestTimeout);
      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;
      final remote = PeerInfo.fromJson(decoded);

      final rawChunks =
          remote.availableChunksByFile.containsKey(manifest.fileId)
              ? remote.availableChunksByFile[manifest.fileId]!
              : remote.availableChunks;

      final validated = <int>{};
      for (final cid in rawChunks) {
        if (cid >= 0 && cid < manifest.chunkCount) {
          validated.add(cid);
          peer.markChunkAvailableForFile(manifest.fileId, cid);
          PeerManager().addPeerChunk(peer.peerId, cid);
        }
      }
      peer.touch();
      if (peer.connectionStatus == 'stale') {
        peer.connectionStatus = 'available';
      }
      return validated;
    } catch (_) {
      peer.connectionStatus = 'disconnected';
      return null;
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }
}
