import 'dart:convert';
import '../protocol/protocol_constants.dart';

/// Packet structure exchanged over UDP port 8888 for room discovery and peer presence.
class DiscoveryPacket {
  final int protocolVersion;
  final String action; // "DISCOVER_ROOM" | "ROOM_FOUND" | "PEER_DISCOVERY" | "PEER_ANNOUNCE"
  final String? pin;
  final String? roomId;
  final String? peerId;
  final String? ip;
  final int? port;
  final String? deviceName;
  final String? platform;

  DiscoveryPacket({
    this.protocolVersion = kProtocolVersion,
    required this.action,
    this.pin,
    this.roomId,
    this.peerId,
    this.ip,
    this.port,
    this.deviceName,
    this.platform,
  });

  Map<String, dynamic> toJson() => {
        'protocolVersion': protocolVersion,
        'action': action,
        if (pin != null) 'pin': pin,
        if (roomId != null) 'roomId': roomId,
        if (peerId != null) 'peerId': peerId,
        if (ip != null) 'ip': ip,
        if (port != null) 'port': port,
        if (deviceName != null) 'deviceName': deviceName,
        if (platform != null) 'platform': platform,
      };

  String encode() => jsonEncode(toJson());

  factory DiscoveryPacket.fromJson(Map<String, dynamic> json) {
    final parsedVersion = parseProtocolVersion(json['protocolVersion']);
    return DiscoveryPacket(
      protocolVersion: parsedVersion ?? -1,
      action: json['action'] as String? ?? '',
      pin: json['pin'] as String?,
      roomId: json['roomId'] as String?,
      peerId: json['peerId'] as String?,
      ip: json['ip'] as String?,
      port: (json['port'] as num?)?.toInt(),
      deviceName: json['deviceName'] as String?,
      platform: json['platform'] as String?,
    );
  }

  /// Decodes a UDP discovery datagram.
  ///
  /// Legacy packets without `protocolVersion` default to version `1`.
  /// Packets with an explicit unsupported `protocolVersion` or malformed JSON
  /// return `null` so they are never silently accepted.
  static DiscoveryPacket? tryDecode(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return null;
      if (!isSupportedProtocolVersion(decoded['protocolVersion'])) {
        return null;
      }
      return DiscoveryPacket.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }
}
