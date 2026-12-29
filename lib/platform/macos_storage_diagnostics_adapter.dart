import 'dart:io';
import 'platform_capabilities.dart';

typedef MacosProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Parsed BSD `df -k -P` filesystem capacity snapshot in exact bytes.
class MacosDiskSpaceInfo {
  final int totalBytes;
  final int usedBytes;
  final int availableBytes;

  const MacosDiskSpaceInfo({
    required this.totalBytes,
    required this.usedBytes,
    required this.availableBytes,
  });
}

/// macOS implementation of [StorageDiagnosticsAdapter] using BSD-compatible
/// `df -k -P` (1024-byte blocks) with zero extra dependencies and an injectable
/// process runner.
///
/// NOTE: macOS BSD `df` does NOT support GNU `-B1`; block values are explicitly
/// multiplied by `1024` to produce exact byte counts.
class MacosStorageDiagnosticsAdapter implements StorageDiagnosticsAdapter {
  static const int _bytesPerKilobyteBlock = 1024;

  final MacosProcessRunner _runProcess;

  MacosStorageDiagnosticsAdapter({MacosProcessRunner? processRunner})
      : _runProcess = processRunner ?? Process.run;

  @override
  bool get supportsAvailableSpaceQuery => true;

  /// Parses BSD `df -k -P` stdout into [MacosDiskSpaceInfo], converting
  /// 1024-byte blocks to bytes. Returns `null` on malformed or negative output.
  ///
  /// Expected format:
  /// ```text
  /// Filesystem     1024-blocks      Used Available Capacity  Mounted on
  /// /dev/disk3s1s1   482797652 120000000 350000000    26%    /
  /// ```
  static MacosDiskSpaceInfo? parseDfOutput(String stdout) {
    final lines = stdout
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.length < 2) return null;

    final cols = lines.last.split(RegExp(r'\s+'));
    if (cols.length < 6) return null;

    final totalBlocks = int.tryParse(cols[1]);
    final usedBlocks = int.tryParse(cols[2]);
    final availableBlocks = int.tryParse(cols[3]);
    if (totalBlocks == null ||
        usedBlocks == null ||
        availableBlocks == null ||
        totalBlocks < 0 ||
        usedBlocks < 0 ||
        availableBlocks < 0) {
      return null;
    }

    return MacosDiskSpaceInfo(
      totalBytes: totalBlocks * _bytesPerKilobyteBlock,
      usedBytes: usedBlocks * _bytesPerKilobyteBlock,
      availableBytes: availableBlocks * _bytesPerKilobyteBlock,
    );
  }

  /// Queries both available and total bytes using BSD `df -k -P <path>`.
  Future<CapabilityResult<MacosDiskSpaceInfo>> getDiskSpaceInfo(
    String path,
  ) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      return CapabilityResult.failed(
        'Cannot query free disk space for an empty path on macOS.',
      );
    }

    try {
      final result = await _runProcess('df', ['-k', '-P', trimmed]);
      if (result.exitCode != 0) {
        final stderr = result.stderr.toString().trim();
        return CapabilityResult.failed(
          'macOS disk-space query failed for "$trimmed": '
          '${stderr.isNotEmpty ? stderr : 'exit code ${result.exitCode}'}',
        );
      }

      final parsed = parseDfOutput(result.stdout.toString());
      if (parsed == null) {
        return CapabilityResult.failed(
          'Unexpected macOS df output for "$trimmed": '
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
        'Failed to query macOS disk space for "$trimmed": $e',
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
        infoResult.message ?? 'macOS disk-space query unsupported.',
      );
    }
    return CapabilityResult.failed(
      infoResult.message ?? 'macOS disk-space query failed.',
      error: infoResult.error,
    );
  }
}
