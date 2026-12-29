import 'dart:io';
import 'platform_capabilities.dart';

typedef WindowsProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Windows implementation of [StorageDiagnosticsAdapter] using built-in
/// PowerShell / .NET `System.IO.DriveInfo.AvailableFreeSpace` with zero
/// extra native plugin dependencies.
class WindowsStorageDiagnosticsAdapter implements StorageDiagnosticsAdapter {
  final WindowsProcessRunner _runProcess;

  WindowsStorageDiagnosticsAdapter({WindowsProcessRunner? processRunner})
      : _runProcess = processRunner ?? Process.run;

  @override
  bool get supportsAvailableSpaceQuery => true;

  /// Extracts a single Windows drive letter (`A`–`Z`) from [path], or returns
  /// `null` if the path does not start with a valid drive prefix (e.g. `C:\`).
  static String? extractDriveLetter(String path) {
    final trimmed = path.trim();
    if (trimmed.length < 2) return null;
    final match = RegExp(r'^([a-zA-Z]):').firstMatch(trimmed);
    return match?.group(1)?.toUpperCase();
  }

  @override
  Future<CapabilityResult<int>> getAvailableStorageBytes(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      return CapabilityResult.failed(
        'Cannot query free disk space for an empty path on Windows.',
      );
    }

    // Resolve relative paths against the current working directory.
    final effectivePath = extractDriveLetter(trimmed) != null
        ? trimmed
        : Directory(trimmed).absolute.path;

    final driveLetter = extractDriveLetter(effectivePath);
    if (driveLetter == null) {
      return CapabilityResult.failed(
        'Invalid or unsupported Windows drive path: "$path".',
      );
    }

    try {
      final result = await _runProcess(
        'powershell',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          "[System.IO.DriveInfo]::new('$driveLetter').AvailableFreeSpace",
        ],
      );

      if (result.exitCode != 0) {
        final stderr = result.stderr.toString().trim();
        return CapabilityResult.failed(
          'Windows disk-space query failed for drive $driveLetter: '
          '${stderr.isNotEmpty ? stderr : 'exit code ${result.exitCode}'}',
        );
      }

      final output = result.stdout.toString().trim();
      final bytes = int.tryParse(output);
      if (bytes == null || bytes < 0) {
        return CapabilityResult.failed(
          'Unexpected Windows disk-space output for drive $driveLetter: "$output"',
        );
      }

      return CapabilityResult.supported(bytes);
    } catch (e) {
      return CapabilityResult.failed(
        'Failed to execute Windows disk-space query for drive $driveLetter: $e',
        error: e,
      );
    }
  }
}
