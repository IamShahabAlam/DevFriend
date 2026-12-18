/// Transport-level types shared by the request preparer, the HTTP engine, the response viewer, history
/// and the runner. Pure Dart.
library;

import 'dart:typed_data';

/// Separate failure categories (spec §9.7). HTTP 4xx/5xx are *responses*, never transport errors.
enum TransportErrorKind { invalidUrl, dns, connect, tls, timeout, cancelled, fileAccess, tooLarge, protocol, blocked, unknown }

String transportErrorLabel(TransportErrorKind k) => switch (k) {
      TransportErrorKind.invalidUrl => 'Invalid URL',
      TransportErrorKind.dns => 'DNS lookup failed',
      TransportErrorKind.connect => 'Connection failed',
      TransportErrorKind.tls => 'TLS / certificate error',
      TransportErrorKind.timeout => 'Timed out',
      TransportErrorKind.cancelled => 'Cancelled',
      TransportErrorKind.fileAccess => 'File access failed',
      TransportErrorKind.tooLarge => 'Response too large',
      TransportErrorKind.protocol => 'Protocol error',
      TransportErrorKind.blocked => 'Not sent',
      TransportErrorKind.unknown => 'Request failed',
    };

enum PreparedBodyKind { none, text, urlencoded, multipart, file }

class PreparedFilePart {
  const PreparedFilePart({required this.field, required this.path, this.fileName, this.contentType});
  final String field;

  /// Absolute path of the user-selected private copy.
  final String path;
  final String? fileName;
  final String? contentType;
}

/// Fully resolved body ready to send.
class PreparedBody {
  const PreparedBody.none() : kind = PreparedBodyKind.none, text = null, fields = const [], files = const [], filePath = null;
  const PreparedBody.text(String this.text) : kind = PreparedBodyKind.text, fields = const [], files = const [], filePath = null;
  const PreparedBody.urlencoded(this.fields) : kind = PreparedBodyKind.urlencoded, text = null, files = const [], filePath = null;
  const PreparedBody.multipart(this.fields, this.files) : kind = PreparedBodyKind.multipart, text = null, filePath = null;
  const PreparedBody.file(String this.filePath) : kind = PreparedBodyKind.file, text = null, fields = const [], files = const [];

  final PreparedBodyKind kind;
  final String? text;

  /// urlencoded / multipart text fields, ordered, duplicates allowed.
  final List<MapEntry<String, String>> fields;
  final List<PreparedFilePart> files;
  final String? filePath;
}

/// A request after variable resolution, auth application and validation: exactly what is sent.
class PreparedRequest {
  PreparedRequest({
    required this.method,
    required this.url,
    this.headers = const [],
    this.body = const PreparedBody.none(),
    this.timeout = const Duration(seconds: 30),
    this.followRedirects = true,
    this.maxRedirects = 10,
    this.useCookies = false,
    this.cookieScope = 'default',
  });

  final String method;

  /// Final, encoded URL string.
  final String url;

  /// Ordered header rows; duplicates allowed.
  final List<MapEntry<String, String>> headers;
  final PreparedBody body;
  final Duration timeout;
  final bool followRedirects;
  final int maxRedirects;

  /// Use the in-memory cookie jar for [cookieScope] (off by default, spec §9.6).
  final bool useCookies;
  final String cookieScope;
}

class RedirectHop {
  const RedirectHop({required this.status, required this.from, required this.to, required this.method, this.crossOrigin = false, this.strippedCredentials = false});
  final int status;
  final String from;
  final String to;

  /// Method used for the follow-up request.
  final String method;
  final bool crossOrigin;

  /// Authorization / Cookie headers removed before following.
  final bool strippedCredentials;
}

/// Result of one execution. Either an HTTP response ([status] != null, [errorKind] == null) or a transport
/// failure with its category. Never synthesised: every field comes from the actual exchange.
class ApiResponseData {
  ApiResponseData({
    this.status,
    this.reason,
    this.headers = const [],
    Uint8List? bodyPreview,
    this.bodyFilePath,
    this.bodyBytes = 0,
    this.wireBytes,
    this.previewTruncated = false,
    this.limitExceeded = false,
    this.elapsed = Duration.zero,
    required this.requestUrl,
    String? finalUrl,
    this.method = 'GET',
    this.redirects = const [],
    this.warnings = const [],
    this.errorKind,
    this.errorMessage,
    this.requestMayHaveBeenSent = false,
    DateTime? startedAt,
  })  : bodyPreview = bodyPreview ?? Uint8List(0),
        finalUrl = finalUrl ?? requestUrl,
        startedAt = startedAt ?? DateTime.now().toUtc();

  final int? status;
  final String? reason;

  /// Response headers in received order; repeated headers (e.g. Set-Cookie) stay separate.
  final List<MapEntry<String, String>> headers;

  /// First bytes of the (decompressed) body, at most the in-memory preview cap (2 MB).
  final Uint8List bodyPreview;

  /// Full body on disk when it exceeded the preview cap (up to the 50 MB disk limit).
  final String? bodyFilePath;

  /// Decompressed body bytes received.
  final int bodyBytes;

  /// Bytes on the wire when known (no content-encoding and a Content-Length); null = unavailable.
  final int? wireBytes;
  final bool previewTruncated;

  /// The body exceeded the disk limit and the download was stopped.
  final bool limitExceeded;

  /// Monotonic elapsed time from send to the last body byte.
  final Duration elapsed;
  final String requestUrl;
  final String finalUrl;
  final String method;
  final List<RedirectHop> redirects;
  final List<String> warnings;
  final TransportErrorKind? errorKind;
  final String? errorMessage;

  /// For cancel/timeout: the request may already have reached the server (side effects cannot be undone).
  final bool requestMayHaveBeenSent;
  final DateTime startedAt;

  bool get isHttp => status != null && errorKind == null;

  String? header(String name) {
    final n = name.toLowerCase();
    for (final h in headers) {
      if (h.key.toLowerCase() == n) return h.value;
    }
    return null;
  }

  List<String> headerAll(String name) {
    final n = name.toLowerCase();
    return [for (final h in headers) if (h.key.toLowerCase() == n) h.value];
  }

  String? get contentType => header('content-type');
}

/// Progress callback for large transfers.
typedef TransferProgress = void Function(int received, int? total);
