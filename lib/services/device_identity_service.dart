import 'dart:io';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import '../models/device.dart';
import '../platform/platform_info.dart';

/// Resolves and normalizes human-readable device names without conflating
/// display names with stable `peerId` identities.
class DeviceIdentityService {
  const DeviceIdentityService._();

  static const Set<String> _genericDefaultNames = {
    'fluxshare',
    'flux share',
    'fluxshare device',
    'receiver',
    'unknown',
    'unknown device',
  };

  /// Returns `true` when [raw] is null, empty, whitespace-only, or a known
  /// generic placeholder name that should not overwrite a real device name.
  static bool isGenericDefaultName(String? raw) {
    if (raw == null) return true;
    final normalized = raw.trim().toLowerCase();
    if (normalized.isEmpty) return true;
    return _genericDefaultNames.contains(normalized);
  }

  /// Selects the best display name when registering or updating a peer,
  /// guaranteeing a generic/empty incoming name never clobbers a valid
  /// existing name.
  static String mergeDeviceName({
    String? incoming,
    String? existing,
    String fallback = 'FluxShare Device',
  }) {
    final trimmedIncoming = incoming?.trim() ?? '';
    final trimmedExisting = existing?.trim() ?? '';

    if (trimmedIncoming.isNotEmpty && !isGenericDefaultName(trimmedIncoming)) {
      return trimmedIncoming;
    }
    if (trimmedExisting.isNotEmpty && !isGenericDefaultName(trimmedExisting)) {
      return trimmedExisting;
    }
    // Never let an incoming generic placeholder (e.g. "Receiver") overwrite
    // an already-populated entry name.
    if (trimmedExisting.isNotEmpty) return trimmedExisting;
    if (trimmedIncoming.isNotEmpty) return trimmedIncoming;
    return fallback;
  }

  /// Formats an Android manufacturer + model pair cleanly without repeating
  /// the manufacturer prefix (e.g. `"Samsung Galaxy S24"` or `"Pixel 8"`).
  static String formatAndroidName(String? manufacturer, String? model) {
    final mfg = manufacturer?.trim() ?? '';
    final mdl = model?.trim() ?? '';
    if (mdl.isEmpty && mfg.isEmpty) return '';
    if (mdl.isEmpty) return mfg;
    if (mfg.isEmpty || mdl.toLowerCase().startsWith(mfg.toLowerCase())) {
      return mdl;
    }
    return '$mfg $mdl';
  }

  /// Resolves the host operating system's human-readable device name using
  /// `device_info_plus` with safe fallbacks for desktop/test environments.
  static Future<String> resolveLocalDeviceName({
    DeviceInfoPlugin? deviceInfo,
  }) async {
    final plugin = deviceInfo ?? DeviceInfoPlugin();
    try {
      if (PlatformInfo.isAndroid) {
        final info = await plugin.androidInfo;
        final name = formatAndroidName(info.manufacturer, info.model);
        if (!isGenericDefaultName(name)) return name;
      } else if (PlatformInfo.isIOS) {
        final info = await plugin.iosInfo;
        final name = info.name.trim();
        if (!isGenericDefaultName(name)) return name;
        final model = info.model.trim();
        if (!isGenericDefaultName(model)) return model;
      } else if (PlatformInfo.isWindows) {
        final info = await plugin.windowsInfo;
        final name = info.computerName.trim();
        if (!isGenericDefaultName(name)) return name;
      } else if (PlatformInfo.isLinux) {
        final host = _safeLocalHostname();
        if (!isGenericDefaultName(host)) return host!;
        final info = await plugin.linuxInfo;
        final name = info.prettyName.trim();
        if (!isGenericDefaultName(name)) return name;
      } else if (PlatformInfo.isMacOS) {
        final info = await plugin.macOsInfo;
        final name = info.computerName.trim();
        if (!isGenericDefaultName(name)) return name;
      }
    } catch (e) {
      debugPrint('[DeviceIdentityService] device_info_plus lookup failed: $e');
    }

    final hostname = _safeLocalHostname();
    if (!isGenericDefaultName(hostname)) return hostname!;

    final platformLabel =
        DevicePlatform.fromString(PlatformInfo.currentPlatformId).displayName;
    return '$platformLabel Device';
  }

  static String? _safeLocalHostname() {
    try {
      final host = Platform.localHostname.trim();
      return host.isEmpty ? null : host;
    } catch (_) {
      return null;
    }
  }
}
