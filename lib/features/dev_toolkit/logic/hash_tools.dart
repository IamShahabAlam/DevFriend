import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' as crypto;

/// KIT-08 hashing. SHA-256 is the default; MD5 and SHA-1 are offered for legacy checksum comparison
/// only (both are broken for security purposes).
enum HashAlgo {
  sha256('SHA-256', legacy: false),
  sha512('SHA-512', legacy: false),
  sha1('SHA-1', legacy: true),
  md5('MD5', legacy: true);

  const HashAlgo(this.label, {required this.legacy});
  final String label;
  final bool legacy;

  crypto.Hash get hash => switch (this) {
        HashAlgo.sha256 => crypto.sha256,
        HashAlgo.sha512 => crypto.sha512,
        HashAlgo.sha1 => crypto.sha1,
        HashAlgo.md5 => crypto.md5,
      };

  int get hexLength => switch (this) {
        HashAlgo.sha256 => 64,
        HashAlgo.sha512 => 128,
        HashAlgo.sha1 => 40,
        HashAlgo.md5 => 32,
      };
}

enum HashMatch { match, mismatch, invalidExpected }

class HashTools {
  HashTools._();

  static String text(String input, HashAlgo algo) => algo.hash.convert(utf8.encode(input)).toString();

  static String bytes(List<int> input, HashAlgo algo) => algo.hash.convert(input).toString();

  /// Normalizes a pasted expected hash: trims, drops spaces/colons, lowercases, and accepts
  /// `sha256:<hex>` / `<hex>  filename` (sha256sum output) forms.
  static String normalizeExpected(String s) {
    var v = s.trim();
    final colon = RegExp(r'^(sha-?\d+|md5):', caseSensitive: false).firstMatch(v);
    if (colon != null) v = v.substring(colon.end);
    v = v.split(RegExp(r'\s{2,}|\s\*')).first; // "<hex>  file" or "<hex> *file"
    return v.replaceAll(RegExp(r'[\s:]'), '').toLowerCase();
  }

  static HashMatch compare(String actualHex, String expected, HashAlgo algo) {
    final e = normalizeExpected(expected);
    if (e.length != algo.hexLength || !RegExp(r'^[0-9a-f]+$').hasMatch(e)) return HashMatch.invalidExpected;
    return e == actualHex.toLowerCase() ? HashMatch.match : HashMatch.mismatch;
  }
}

/// Progress events from [FileHashJob].
sealed class HashEvent {}

class HashProgress extends HashEvent {
  HashProgress(this.done, this.total);
  final int done;
  final int total;
}

class HashDone extends HashEvent {
  HashDone(this.hex, this.bytes);
  final String hex;
  final int bytes;
}

class HashFailed extends HashEvent {
  HashFailed(this.message);
  final String message;
}

/// Streams a file through the digest in a separate isolate (64 KiB chunks), reporting progress. The
/// isolate is killed on [cancel], so even a huge file stops immediately.
class FileHashJob {
  FileHashJob._(this._isolate, this._port, this.events);

  final Isolate _isolate;
  final ReceivePort _port;
  final Stream<HashEvent> events;
  bool _closed = false;

  static Future<FileHashJob> start(String path, HashAlgo algo) async {
    final port = ReceivePort();
    final iso = await Isolate.spawn(_entry, [port.sendPort, path, algo.index], errorsAreFatal: true, onError: port.sendPort, onExit: port.sendPort);
    late FileHashJob job;
    final ctrl = StreamController<HashEvent>();
    port.listen((msg) {
      if (msg is List && msg.isNotEmpty && msg[0] == 'p') {
        ctrl.add(HashProgress(msg[1] as int, msg[2] as int));
      } else if (msg is List && msg.isNotEmpty && msg[0] == 'd') {
        ctrl.add(HashDone(msg[1] as String, msg[2] as int));
        job._finish(ctrl);
      } else if (msg is List && msg.isNotEmpty && msg[0] == 'e') {
        ctrl.add(HashFailed(msg[1] as String));
        job._finish(ctrl);
      } else if (msg is List) {
        // onError: [error, stack]
        ctrl.add(HashFailed('Hashing failed: ${msg.first}'));
        job._finish(ctrl);
      } else if (msg == null) {
        // onExit without a result (killed).
        job._finish(ctrl);
      }
    });
    job = FileHashJob._(iso, port, ctrl.stream);
    return job;
  }

  void _finish(StreamController<HashEvent> ctrl) {
    if (_closed) return;
    _closed = true;
    _port.close();
    ctrl.close();
  }

  void cancel() {
    _isolate.kill(priority: Isolate.immediate);
  }

  static Future<void> _entry(List<Object?> args) async {
    final send = args[0] as SendPort;
    final path = args[1] as String;
    final algo = HashAlgo.values[args[2] as int];
    try {
      final f = File(path);
      final total = await f.length();
      final out = _DigestSink();
      final input = algo.hash.startChunkedConversion(out);
      var done = 0;
      var lastReport = DateTime.now();
      await for (final chunk in f.openRead()) {
        input.add(chunk);
        done += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastReport).inMilliseconds >= 100) {
          lastReport = now;
          send.send(['p', done, total]);
        }
      }
      input.close();
      send.send(['p', done, total]);
      send.send(['d', out.value.toString(), done]);
    } on FileSystemException catch (e) {
      send.send(['e', 'The file could not be read: ${e.osError?.message ?? e.message}']);
    } catch (e) {
      send.send(['e', 'Hashing failed: $e']);
    }
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
