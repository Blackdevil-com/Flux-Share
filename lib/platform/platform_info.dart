import 'dart:io';
import '../models/device.dart';

/// Platform-independent identity and classification helpers for FluxShare.
///
/// Centralizes OS detection so core networking and transfer modules avoid
/// ad-hoc `Platform.is*` chains and never misclassify unknown operating systems
/// as Android.
class PlatformInfo {
  const PlatformInfo._();

  static bool get isAndroid => Platform.isAndroid;
  static bool get isIOS => Platform.isIOS;
  static bool get isWindows => Platform.isWindows;
  static bool get isLinux => Platform.isLinux;
  static bool get isMacOS => Platform.isMacOS;
  static bool get isMobile => Platform.isAndroid || Platform.isIOS;
  static bool get isDesktop =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Canonical wire identifier for the host operating system:
  /// `'android'`, `'ios'`, `'windows'`, `'linux'`, `'macos'`, or `'unknown'`.
  static String get currentPlatformId {
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isMacOS) return 'macos';
    return 'unknown';
  }

  /// Current OS mapped to [DevicePlatform].
  static DevicePlatform get currentDevicePlatform =>
      DevicePlatform.fromString(currentPlatformId);

  /// Normalizes a wire or display platform string to a canonical identifier.
  /// Unrecognized or empty strings return `'unknown'`.
  static String normalizePlatformId(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'iphone':
      case 'ios':
        return 'ios';
      case 'android':
        return 'android';
      case 'windows':
      case 'win32':
      case 'pc':
        return 'windows';
      case 'linux':
        return 'linux';
      case 'macos':
      case 'mac':
      case 'osx':
      case 'darwin':
        return 'macos';
      default:
        return 'unknown';
    }
  }
}
