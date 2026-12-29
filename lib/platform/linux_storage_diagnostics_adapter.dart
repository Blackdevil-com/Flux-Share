import 'dart:io';
import 'platform_capabilities.dart';

typedef LinuxProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Parsed POSIX `df -B1 -P` filesystem capacity snapshot.
class LinuxDiskSpaceInfo {
  final int totalBytes;
  final int usedBytes;
  final int availableBytes;

  const LinuxDiskSpaceInfo({
    required this.totalBytes,
    required this.usedBytes,
    required this.availableBytes,
  });
}

/// Linux implementation of [StorageDiagnosticsAdapter] using POSIX `df -B1 -P`
/// with zero extra native dependencies and an injectable process runner.
class LinuxStorageDiagnosticsAdapter implements StorageDiagnosticsAdapter {
  final LinuxProcessRunner _runProcess;

  LinuxStorageDiagnosticsAdapter({LinuxProcessRunner? processRunner})
      : _runProcess = processRunner ?? Process.run;

  @override
  bool get supportsAvailableSpaceQuery => true;

  /// Parses POSIX `df -B1 -P` stdout into [LinuxDiskSpaceInfo], returning
  /// `null` if the output is malformed or missing numeric columns.
  ///
  /// Expected format:
  /// ```text
  /// Filesystem     1-blocks      Used Available Capacity Mounted on
  /// /dev/nvme0n1p2 500000000000  ...  250000000000  50% /
  /// ```
  static LinuxDiskSpaceInfo? parseDfOutput(String stdout) {
    final lines = stdout
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.length < 2) return null;

    // Last non-empty line holds the target filesystem entry.
    final cols = lines.last.split(RegExp(r'\s+'));
    if (cols.length < 6) return null;

    final total = int.tryParse(cols[1]);
    final used = int.tryParse(cols[2]);
    final available = int.tryParse(cols[3]);
    if (total == null ||
        used == null ||
        available == null ||
        total < 0 ||
        used < 0 ||
        available < 0) {
      return null;
    }

    return LinuxDiskSpaceInfo(
      totalBytes: total,
      usedBytes: used,
      availableBytes: available,
    );
  }

  /// Queries both available and total bytes using `df -B1 -P <path>`.
  Future<CapabilityResult<LinuxDiskSpaceInfo>> getDiskSpaceInfo(
    String path,
  ) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      return CapabilityResult.failed(
        'Cannot query free disk space for an empty path on Linux.',
      );
    }

    try {
      final result = await _runProcess('df', ['-B1', '-P', trimmed]);
      if (result.exitCode != 0) {
        final stderr = result.stderr.toString().trim();
        return CapabilityResult.failed(
          'Linux disk-space query failed for "$trimmed": '
          '${stderr.isNotEmpty ? stderr : 'exit code ${result.exitCode}'}',
        );
      }

      final parsed = parseDfOutput(result.stdout.toString());
      if (parsed == null) {
        return CapabilityResult.failed(
          'Unexpected Linux df output for "$trimmed": '
          '"${result.stdout.toString().trim()}"',
        );
      }

      return CapabilityResult.supported(parsed);
    } on ProcessException catch (e) {
      return CapabilityResult.failed(
        'Failed to execute df for "$trimmed": ${e.message}',
        error: e,
      );
    } catch (e) {
      return CapabilityResult.failed(
        'Failed to query Linux disk space for "$trimmed": $e',
        error: e,
      );
    }
  }

  @override
  Future<CapabilityResult<int>> getAvailableStorageBytes(String path) async {
    final infoResult = await getDiskSpaceInfo(path);
    if (infoResult.isSupported && infoResult.value != null) {
      return CapabilityResult.supported(infoResult.value!.availableBytes);
    }
    if (infoResult.isUnsupported) {
      return CapabilityResult.unsupported(
        infoResult.message ?? 'Linux disk-space query unsupported.',
      );
    }
    return CapabilityResult.failed(
      infoResult.message ?? 'Linux disk-space query failed.',
      error: infoResult.error,
    );
  }
}
