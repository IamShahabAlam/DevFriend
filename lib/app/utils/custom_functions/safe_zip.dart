import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Thrown when an archive violates [SafeZipLimits] or is malformed.
class SafeZipException implements Exception {
  SafeZipException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SafeZipLimits {
  const SafeZipLimits({
    this.maxArchiveBytes = 50 * 1000 * 1000,
    this.maxTotalBytes = 200 * 1000 * 1000,
    this.maxEntryBytes = 100 * 1000 * 1000,
    this.maxEntries = 10000,
    this.maxRatio = 200,
  });

  /// Size of the .zip file itself.
  final int maxArchiveBytes;

  /// Sum of all expanded entries.
  final int maxTotalBytes;
  final int maxEntryBytes;
  final int maxEntries;

  /// Expanded/compressed ratio allowed for entries larger than 1 MB (zip-bomb guard).
  final int maxRatio;
}

/// One validated, fully expanded entry.
class SafeZipEntry {
  const SafeZipEntry(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

/// Reads a ZIP entirely in memory, never extracting to disk, with:
/// - path validation (no absolute paths, drive letters, backslashes, `..` segments, empty segments or
///   control characters), so entry names can never escape a target directory;
/// - a hard cap on expanded bytes enforced *during* decompression (a lying header cannot cause an
///   unbounded allocation), per entry and in total;
/// - entry-count and compression-ratio limits;
/// - symbolic links rejected.
class SafeZip {
  SafeZip._();

  static final RegExp _control = RegExp(r'[\x00-\x1f\x7f]');

  /// True when [name] is a safe relative path inside the archive.
  static bool isSafePath(String name) {
    if (name.isEmpty || name.length > 512) return false;
    if (name.startsWith('/') || name.contains('\\') || name.contains(':') || _control.hasMatch(name)) return false;
    final parts = name.endsWith('/') ? name.substring(0, name.length - 1).split('/') : name.split('/');
    for (final p in parts) {
      if (p.isEmpty || p == '.' || p == '..') return false;
    }
    return true;
  }

  /// Decodes [zipBytes]; directories are skipped. Throws [SafeZipException] on any violation.
  static List<SafeZipEntry> read(Uint8List zipBytes, {SafeZipLimits limits = const SafeZipLimits(), bool Function(String name)? allow}) {
    if (zipBytes.length > limits.maxArchiveBytes) {
      throw SafeZipException('The archive is larger than ${limits.maxArchiveBytes ~/ 1000000} MB.');
    }
    if (!_hasEndOfCentralDirectory(zipBytes)) throw SafeZipException('This is not a valid ZIP archive.');
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(zipBytes);
    } catch (e) {
      throw SafeZipException('This is not a valid ZIP archive.');
    }
    if (archive.length > limits.maxEntries) {
      throw SafeZipException('The archive has too many entries (${archive.length}).');
    }
    final out = <SafeZipEntry>[];
    var total = 0;
    for (final f in archive) {
      if (!isSafePath(f.name)) throw SafeZipException('Unsafe path in archive: "${f.name}".');
      if (f.isSymbolicLink) throw SafeZipException('Symbolic links are not allowed: "${f.name}".');
      if (!f.isFile) continue;
      if (allow != null && !allow(f.name)) throw SafeZipException('Unexpected file in archive: "${f.name}".');
      final remaining = limits.maxTotalBytes - total;
      final cap = remaining < limits.maxEntryBytes ? remaining : limits.maxEntryBytes;
      final output = _CappedOutput(cap, f.name);
      try {
        f.decompress(output);
      } on SafeZipException {
        rethrow;
      } catch (e) {
        throw SafeZipException('Could not read "${f.name}" (corrupt entry).');
      }
      final bytes = Uint8List.fromList(output.getBytes());
      final compressed = f.rawContent?.length ?? bytes.length;
      if (bytes.length > 1000000 && compressed > 0 && bytes.length / compressed > limits.maxRatio) {
        throw SafeZipException('Suspicious compression ratio for "${f.name}".');
      }
      total += bytes.length;
      out.add(SafeZipEntry(f.name, bytes));
      f.clear();
    }
    return out;
  }
}

/// A ZIP must end with an end-of-central-directory record (signature PK\x05\x06) within the last
/// 22 + 65535 bytes (maximum comment length).
bool _hasEndOfCentralDirectory(Uint8List b) {
  if (b.length < 22) return false;
  final stop = b.length - 22 - 65535 < 0 ? 0 : b.length - 22 - 65535;
  for (var i = b.length - 22; i >= stop; i--) {
    if (b[i] == 0x50 && b[i + 1] == 0x4b && b[i + 2] == 0x05 && b[i + 3] == 0x06) return true;
  }
  return false;
}

class _CappedOutput extends OutputMemoryStream {
  _CappedOutput(this.cap, this.name) : super(size: 64 * 1024);
  final int cap;
  final String name;

  void _check(int add) {
    if (length + add > cap) throw SafeZipException('"$name" expands beyond the allowed size.');
  }

  @override
  void reserve(int total) {
    if (total > cap) throw SafeZipException('"$name" expands beyond the allowed size.');
    super.reserve(total);
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _check(count);
    super.writeBackReference(distance, count);
  }
}
