import 'dart:async';
import 'dart:io';

/// Manages physical chunk reading, writing, and preallocation at exact byte offsets.
class ChunkManager {
  /// Preallocates destination file on disk.
  static Future<void> preallocateFile(File destFile, int fileSize) async {
    final parent = destFile.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final raf = await destFile.open(mode: FileMode.write);
    try {
      await raf.truncate(fileSize);
      await raf.flush();
    } finally {
      await raf.close();
    }
  }

  /// Reads a specific chunk slice from a file on disk for serving/forwarding.
  static Future<List<int>> readChunk(File file, int offset, int length) async {
    if (!await file.exists()) {
      throw FileSystemException('Source file does not exist', file.path);
    }
    final raf = await file.open(mode: FileMode.read);
    try {
      await raf.setPosition(offset);
      return await raf.read(length);
    } finally {
      await raf.close();
    }
  }
}

/// A serialized writer session for writing downloaded chunks safely into a
/// destination file.
///
/// Chaining writes prevents file-pointer races when multiple workers complete
/// chunks concurrently. Flushing is performed periodically every
/// [flushEveryNChunks] writes (default `8`) instead of forcing an `fsync`
/// barrier on every single chunk, while keeping OS page-cache visibility
/// immediate for cooperative forwarding and guaranteeing a final flush on
/// explicit [flush] and [close] (before `TransferEngine`'s 3-tier integrity
/// verification gate and checkpoint deletion).
class ChunkWriterSession {
  static const int defaultFlushEveryNChunks = 8;

  final File file;
  final int totalSize;
  final int flushEveryNChunks;

  RandomAccessFile? _raf;
  Future<void> _writeQueue = Future.value();
  bool _isOpen = false;
  int _totalWrites = 0;
  int _totalFlushes = 0;
  int _writesSinceFlush = 0;

  ChunkWriterSession({
    required this.file,
    required this.totalSize,
    this.flushEveryNChunks = defaultFlushEveryNChunks,
  }) : assert(flushEveryNChunks >= 1);

  bool get isOpen => _isOpen;
  int get totalWrites => _totalWrites;
  int get totalFlushes => _totalFlushes;
  int get writesSinceFlush => _writesSinceFlush;

  /// Opens the file for writing and preallocates space.
  Future<void> open() async {
    if (_isOpen) return;
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    _raf = await file.open(mode: FileMode.write);
    await _raf!.truncate(totalSize);
    await _raf!.flush();
    _totalFlushes++;
    _writesSinceFlush = 0;
    _isOpen = true;
  }

  /// Safely writes verified chunk buffers sequentially at [offset] in a single
  /// serialized disk operation.
  Future<void> writeVerifiedChunk(int offset, List<List<int>> buffers) {
    return _enqueueWrite(offset, buffers);
  }

  /// Sequentially writes a chunk at [offset] with thread-safe file positioning.
  Future<void> writeChunk(int offset, List<int> bytes) {
    return _enqueueWrite(offset, [bytes]);
  }

  Future<void> _enqueueWrite(int offset, List<List<int>> buffers) {
    if (!_isOpen || _raf == null) {
      return Future.error(StateError('Writer session is not open'));
    }

    final completer = Completer<void>();
    _writeQueue = _writeQueue.catchError((_) {}).then((_) async {
      try {
        if (_raf != null && _isOpen) {
          await _raf!.setPosition(offset);
          for (final buf in buffers) {
            await _raf!.writeFrom(buf);
          }
          _totalWrites++;
          _writesSinceFlush++;
          if (_writesSinceFlush >= flushEveryNChunks) {
            await _raf!.flush();
            _totalFlushes++;
            _writesSinceFlush = 0;
          }
        }
        completer.complete();
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });

    return completer.future;
  }

  /// Explicitly drains queued writes and flushes dirty buffers to disk.
  Future<void> flush() {
    if (!_isOpen || _raf == null) {
      return Future.value();
    }

    final completer = Completer<void>();
    _writeQueue = _writeQueue.catchError((_) {}).then((_) async {
      try {
        if (_raf != null && _isOpen && _writesSinceFlush > 0) {
          await _raf!.flush();
          _totalFlushes++;
          _writesSinceFlush = 0;
        }
        completer.complete();
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });

    return completer.future;
  }

  /// Drains pending writes, flushes, and closes the file handle.
  Future<void> close({bool truncateToExactSize = true}) async {
    if (!_isOpen) return;
    _isOpen = false;
    try {
      await _writeQueue; // Wait for any pending write to finish
    } catch (_) {}
    if (_raf != null) {
      try {
        if (truncateToExactSize) {
          await _raf!.truncate(totalSize);
        }
        await _raf!.flush();
        _totalFlushes++;
        _writesSinceFlush = 0;
        await _raf!.close();
      } catch (_) {}
      _raf = null;
    }
  }
}
