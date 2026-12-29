import '../platform/platform_info.dart';

enum DevicePlatform {
  iPhone,
  Android,
  Windows,
  Linux,
  macOS,
  Unknown;

  String get displayName {
    switch (this) {
      case DevicePlatform.iPhone:
        return 'iPhone';
      case DevicePlatform.Android:
        return 'Android';
      case DevicePlatform.Windows:
        return 'Windows';
      case DevicePlatform.Linux:
        return 'Linux';
      case DevicePlatform.macOS:
        return 'macOS';
      case DevicePlatform.Unknown:
        return 'Unknown';
    }
  }

  static DevicePlatform fromString(String val) {
    switch (PlatformInfo.normalizePlatformId(val)) {
      case 'ios':
        return DevicePlatform.iPhone;
      case 'android':
        return DevicePlatform.Android;
      case 'windows':
        return DevicePlatform.Windows;
      case 'linux':
        return DevicePlatform.Linux;
      case 'macos':
        return DevicePlatform.macOS;
      case 'unknown':
      default:
        return DevicePlatform.Unknown;
    }
  }
}

class Device {
  final String id;
  final String name;
  final DevicePlatform platform;
  final bool isAvailable;
  final int signalStrength; // 1-4
  final String? ip;

  const Device({
    required this.id,
    required this.name,
    required this.platform,
    required this.isAvailable,
    required this.signalStrength,
    this.ip,
  });

  Device copyWith({
    String? id,
    String? name,
    DevicePlatform? platform,
    bool? isAvailable,
    int? signalStrength,
    String? ip,
  }) {
    return Device(
      id: id ?? this.id,
      name: name ?? this.name,
      platform: platform ?? this.platform,
      isAvailable: isAvailable ?? this.isAvailable,
      signalStrength: signalStrength ?? this.signalStrength,
      ip: ip ?? this.ip,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'platform': platform.displayName,
      'isAvailable': isAvailable,
      'signalStrength': signalStrength,
      'ip': ip,
    };
  }

  factory Device.fromMap(Map<String, dynamic> map) {
    return Device(
      id: map['id'] ?? '',
      name: map['name'] ?? '',
      platform: DevicePlatform.fromString(map['platform'] ?? ''),
      isAvailable: map['isAvailable'] ?? true,
      signalStrength: map['signalStrength'] ?? 4,
      ip: map['ip'] as String?,
    );
  }
}
