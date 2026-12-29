/// Canonical FluxShare local-network protocol constants and version helpers.
///
/// Protocol versioning is strictly additive and backward-compatible in v1:
/// - Messages omitting `protocolVersion` are treated as version `1` (legacy).
/// - Explicit versions greater than [kProtocolVersion] or `< 1` are flagged as
///   unsupported and must not be silently accepted as compatible.
const int kProtocolVersion = 1;

/// Canonical UDP discovery action strings (port 8888).
class DiscoveryActions {
  const DiscoveryActions._();

  static const String discoverRoom = 'DISCOVER_ROOM';
  static const String roomFound = 'ROOM_FOUND';
  static const String peerDiscovery = 'PEER_DISCOVERY';
  static const String peerAnnounce = 'PEER_ANNOUNCE';

  static const Set<String> all = {
    discoverRoom,
    roomFound,
    peerDiscovery,
    peerAnnounce,
  };
}

/// Canonical WebSocket control/signaling event type strings (`/ws`).
class WsEventTypes {
  const WsEventTypes._();

  static const String peerJoin = 'PEER_JOIN';
  static const String peerJoined = 'PEER_JOINED';
  static const String receiverJoined = 'RECEIVER_JOINED';
  static const String receiverReady = 'RECEIVER_READY';
  static const String receiverFailed = 'RECEIVER_FAILED';
  static const String heartbeat = 'HEARTBEAT';
  static const String heartbeatAck = 'HEARTBEAT_ACK';
  static const String transferStart = 'TRANSFER_START';
  static const String transferProgress = 'TRANSFER_PROGRESS';
  static const String transferCompleted = 'TRANSFER_COMPLETED';
  static const String transferPaused = 'TRANSFER_PAUSED';
  static const String transferResumed = 'TRANSFER_RESUMED';
  static const String transferCancelled = 'TRANSFER_CANCELLED';
  static const String transferFailed = 'TRANSFER_FAILED';
  static const String chunkAvailable = 'CHUNK_AVAILABLE';
  static const String protocolError = 'PROTOCOL_ERROR';
}

/// Standardized protocol error codes.
class ProtocolErrorCodes {
  const ProtocolErrorCodes._();

  static const String versionMismatch = 'PROTOCOL_VERSION_MISMATCH';
  static const String malformedMessage = 'MALFORMED_MESSAGE';
  static const String unknownEvent = 'UNKNOWN_EVENT';
}

/// Parses an optional `protocolVersion` field from JSON.
///
/// Returns [kProtocolVersion] when the field is absent (`null`) so legacy v1
/// peers remain compatible. Returns `null` when the field is present but not a
/// valid integer (indicating a malformed version value).
int? parseProtocolVersion(dynamic raw) {
  if (raw == null) return kProtocolVersion;
  if (raw is int) return raw;
  if (raw is num && raw == raw.roundToDouble()) return raw.toInt();
  return null;
}

/// Returns `true` when [raw] is either omitted (legacy v1) or explicitly
/// equals a supported protocol version (`1`).
bool isSupportedProtocolVersion(dynamic raw) {
  final parsed = parseProtocolVersion(raw);
  return parsed != null && parsed == kProtocolVersion;
}
