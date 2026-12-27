/// Device-side HTTP execution for the API Lab (spec §9.6, §9.7), built on dio.
///
/// Behaviour summary:
/// * Only `http`/`https` URLs with a host; RFC 9110 token methods and header names; CR/LF/NUL in headers is
///   rejected before anything is sent.
/// * Redirects are followed manually (max [PreparedRequest.maxRedirects]): 301/302 turn POST into GET and drop
///   the body, 303 turns everything except HEAD into GET, 307/308 keep method and body. A hop to another
///   origin strips Authorization, Proxy-Authorization and Cookie headers; an https→http downgrade is never
///   followed (the 3xx is returned with a warning).
/// * TLS certificates are always verified (see [TlsTrustAdapter]). There is no certificate override anywhere.
/// * Repeated request headers are combined into one field (`, `, or `; ` for Cookie): dart:io folds repeated
///   values the same way, which is equivalent per RFC 9110 §5.3. A warning lists the combined names.
/// * The body is streamed: the first [DioHttpEngine.previewCap] bytes stay in memory; larger bodies are also
///   written to a private temporary file up to [DioHttpEngine.diskCap], after which the download is stopped.
/// * Elapsed time comes from a monotonic [Stopwatch]. Wire size is only reported when it is knowable
///   (Content-Length without Content-Encoding); dart:io decompresses transparently otherwise.
/// * `requestMayHaveBeenSent` is best effort: true once request bytes were handed to the socket or response
///   headers arrived, and for cancellations/timeouts whose phase is unknown.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../domain/api_lab/http_types.dart';
import '../../../domain/api_lab/model.dart' show isHttpToken;
import 'cookie_jar.dart';
import 'tls_adapter.dart';

abstract class ApiHttpEngine {
  Future<ApiResponseData> send(PreparedRequest req, {CancelToken? cancel, TransferProgress? onProgress});
}

/// application/x-www-form-urlencoded serialisation (WHATWG URL standard), order and duplicates preserved.
String encodeFormUrlencoded(List<MapEntry<String, String>> fields) =>
    fields.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');

class _Stop implements Exception {
  _Stop(this.kind, this.message);
  final TransportErrorKind kind;
  final String message;
}

class DioHttpEngine implements ApiHttpEngine {
  DioHttpEngine({
    Dio? dio,
    CookieJars? cookies,
    Future<Directory> Function()? bodyDir,
    this.previewCap = 2 * 1024 * 1024,
    this.diskCap = 50 * 1024 * 1024,
  }) : _dio = dio ?? apiLabDio(),
       cookies = cookies ?? CookieJars(),
       _bodyDir = bodyDir ?? _defaultBodyDir;

  final Dio _dio;
  final CookieJars cookies;
  final Future<Directory> Function() _bodyDir;

  /// In-memory body preview cap.
  final int previewCap;

  /// File-backed body limit; the download is stopped beyond it.
  final int diskCap;

  static Future<Directory> _defaultBodyDir() async {
    final d = Directory('${(await getTemporaryDirectory()).path}/api_bodies');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static const _redirectCodes = {301, 302, 303, 307, 308};
  static const _credentialHeaders = {'authorization', 'proxy-authorization', 'cookie'};

  @override
  Future<ApiResponseData> send(PreparedRequest req, {CancelToken? cancel, TransferProgress? onProgress}) async {
    final started = DateTime.now().toUtc();
    final sw = Stopwatch()..start();
    final method = req.method.trim().toUpperCase();
    final warnings = <String>[];

    ApiResponseData fail(
      TransportErrorKind kind,
      String message, {
      bool maybeSent = false,
      String? finalUrl,
      List<RedirectHop> hops = const [],
    }) => ApiResponseData(
      requestUrl: req.url,
      finalUrl: finalUrl,
      method: method,
      errorKind: kind,
      errorMessage: message,
      elapsed: sw.elapsed,
      warnings: warnings,
      redirects: hops,
      requestMayHaveBeenSent: maybeSent,
      startedAt: started,
    );

    // ── Validation (nothing leaves the device when it fails) ──
    if (!isHttpToken(method)) return fail(TransportErrorKind.blocked, 'Invalid HTTP method "${req.method}".');
    final uri = Uri.tryParse(req.url.trim());
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      return fail(TransportErrorKind.invalidUrl, 'Enter a valid http:// or https:// URL with a host.');
    }
    for (final h in req.headers) {
      if (RegExp(r'[\r\n\x00]').hasMatch(h.key) || RegExp(r'[\r\n\x00]').hasMatch(h.value)) {
        return fail(
          TransportErrorKind.blocked,
          'Header "${_printable(h.key)}" contains a line break; header injection is not allowed.',
        );
      }
      if (!isHttpToken(h.key)) return fail(TransportErrorKind.blocked, 'Invalid header name "${_printable(h.key)}".');
    }
    if (cancel?.isCancelled ?? false) return fail(TransportErrorKind.cancelled, 'Cancelled before sending.');

    // Body source (rebuilt per hop because a stream/FormData can only be consumed once).
    final body = req.body;
    if (body.kind == PreparedBodyKind.file && !File(body.filePath!).existsSync()) {
      return fail(TransportErrorKind.fileAccess, 'The body file is not available. Select the file again.');
    }
    for (final f in body.files) {
      if (!File(f.path).existsSync()) {
        return fail(TransportErrorKind.fileAccess, 'Form file "${f.field}" is not available. Select the file again.');
      }
    }

    var timedOut = false;
    var userCancelled = false;
    var capExceeded = false;
    var maybeSent = false;
    CancelToken? hopToken;
    final timer = Timer(req.timeout, () {
      timedOut = true;
      hopToken?.cancel('timeout');
    });
    StreamSubscription<void>? cancelSub;
    if (cancel != null) {
      cancelSub = cancel.whenCancel.asStream().listen((_) {
        userCancelled = true;
        hopToken?.cancel('cancelled');
      });
    }

    final hops = <RedirectHop>[];
    var currentUri = uri;
    var currentMethod = method;
    var sendBody = body.kind != PreparedBodyKind.none;
    var headers = List<MapEntry<String, String>>.of(req.headers);
    final jar = req.useCookies ? cookies.forScope(req.cookieScope) : null;
    var warnedCombine = false;

    try {
      while (true) {
        if (userCancelled) throw _Stop(TransportErrorKind.cancelled, 'Cancelled.');
        if (timedOut) throw _Stop(TransportErrorKind.timeout, 'Timed out after ${req.timeout.inSeconds} s.');
        final hopHeaders = <MapEntry<String, String>>[];
        var droppedLength = false;
        var droppedType = false;
        for (final h in headers) {
          final n = h.key.toLowerCase();
          if (n == 'content-length') {
            droppedLength = true;
            continue;
          }
          if (!sendBody && n == 'content-type') continue;
          if (sendBody && body.kind == PreparedBodyKind.multipart && n == 'content-type') {
            droppedType = true;
            continue;
          }
          hopHeaders.add(h);
        }
        if (hops.isEmpty) {
          if (droppedLength) warnings.add('Content-Length is computed by DevFriend; the manual header was not sent.');
          if (droppedType) {
            warnings.add('Multipart requests use a generated boundary; the manual Content-Type header was not sent.');
          }
        }
        if (jar != null) {
          final c = jar.cookieHeaderFor(currentUri);
          if (c != null) hopHeaders.add(MapEntry('Cookie', c));
        }
        final combined = _combine(hopHeaders);
        if (combined.$2.isNotEmpty && !warnedCombine) {
          warnedCombine = true;
          warnings.add(
            'Repeated headers were combined into one field each (RFC 9110 §5.3): ${combined.$2.join(', ')}.',
          );
        }

        final (data, length) = sendBody ? await _bodyData(body) : (null, null);
        final hdrs = <String, dynamic>{...combined.$1};
        if (length != null) hdrs['Content-Length'] = length.toString();

        hopToken = CancelToken();
        if (timedOut || userCancelled) hopToken.cancel(timedOut ? 'timeout' : 'cancelled');
        final Response<ResponseBody> resp;
        try {
          resp = await _dio.requestUri<ResponseBody>(
            currentUri,
            data: data,
            cancelToken: hopToken,
            onSendProgress: (_, _) => maybeSent = true,
            options: Options(
              method: currentMethod,
              headers: hdrs,
              followRedirects: false,
              validateStatus: (_) => true,
              receiveDataWhenStatusError: true,
              responseType: ResponseType.stream,
              preserveHeaderCase: true,
              sendTimeout: req.timeout,
              receiveTimeout: req.timeout,
            ),
          );
        } on DioException catch (e) {
          throw _classify(e, timedOut: timedOut, userCancelled: userCancelled, sentHint: maybeSent);
        }
        maybeSent = true;
        final status = resp.statusCode ?? 0;
        final respHeaders = _headersOf(resp);
        if (jar != null) {
          jar.storeFrom(currentUri, [
            for (final h in respHeaders)
              if (h.key.toLowerCase() == 'set-cookie') h.value,
          ]);
        }

        final location = _first(respHeaders, 'location');
        if (req.followRedirects && _redirectCodes.contains(status) && location != null) {
          Uri? next;
          try {
            next = currentUri.resolve(location.trim());
          } catch (_) {
            next = null;
          }
          String? stopReason;
          if (next == null || !(next.scheme == 'http' || next.scheme == 'https') || next.host.isEmpty) {
            stopReason =
                'The redirect target "${_printable(location)}" is not a valid http(s) URL; it was not followed.';
          } else if (currentUri.scheme == 'https' && next.scheme == 'http') {
            stopReason =
                'Redirect from HTTPS to plain HTTP ($next) was not followed. Send to the HTTP URL explicitly if intended.';
          } else if (hops.length >= req.maxRedirects) {
            stopReason = 'Stopped after ${req.maxRedirects} redirects; the last redirect response is shown.';
          }
          if (stopReason == null) {
            hopToken.cancel('redirect'); // discard the redirect body
            final crossOrigin =
                next!.scheme != currentUri.scheme ||
                next.host.toLowerCase() != currentUri.host.toLowerCase() ||
                next.port != currentUri.port;
            var nextMethod = currentMethod;
            var keepBody = sendBody;
            if (status == 303) {
              if (currentMethod != 'HEAD') nextMethod = 'GET';
              keepBody = false;
            } else if ((status == 301 || status == 302) && currentMethod == 'POST') {
              nextMethod = 'GET';
              keepBody = false;
            }
            var stripped = false;
            if (crossOrigin) {
              final before = headers.length;
              headers = headers.where((h) => !_credentialHeaders.contains(h.key.toLowerCase())).toList();
              stripped = headers.length != before;
              warnings.add(
                'Redirected to another origin (${next.host}${next.hasPort ? ':${next.port}' : ''})${stripped ? '; Authorization and Cookie headers were not forwarded' : ''}.',
              );
            }
            if (!keepBody && sendBody) {
              headers = headers.where((h) => h.key.toLowerCase() != 'content-type').toList();
            }
            hops.add(
              RedirectHop(
                status: status,
                from: currentUri.toString(),
                to: next.toString(),
                method: nextMethod,
                crossOrigin: crossOrigin,
                strippedCredentials: stripped,
              ),
            );
            currentUri = next;
            currentMethod = nextMethod;
            sendBody = keepBody;
            continue;
          }
          warnings.add(stopReason);
        }

        // ── Final response: stream the body ──
        final contentLength = int.tryParse(_first(respHeaders, 'content-length') ?? '');
        final encoding = _first(respHeaders, 'content-encoding');
        final read = await _readBody(resp.data!.stream, contentLength, onProgress, () {
          capExceeded = true;
          hopToken?.cancel('limit');
        }, () => (timedOut: timedOut, cancelled: userCancelled));
        sw.stop();
        if (read.error != null) {
          if (read.filePath != null) _deleteQuietly(read.filePath!);
          throw read.error!;
        }
        if (capExceeded) {
          warnings.add(
            'The response exceeded the ${_mb(diskCap)} limit; the download was stopped and the body is incomplete.',
          );
        }
        return ApiResponseData(
          status: status,
          reason: resp.statusMessage,
          headers: respHeaders,
          bodyPreview: read.preview,
          bodyFilePath: read.filePath,
          bodyBytes: read.total,
          wireBytes: (encoding == null || encoding.toLowerCase() == 'identity') && contentLength != null && !capExceeded
              ? contentLength
              : null,
          previewTruncated: read.total > read.preview.length,
          limitExceeded: capExceeded,
          elapsed: sw.elapsed,
          requestUrl: req.url,
          finalUrl: currentUri.toString(),
          method: currentMethod,
          redirects: hops,
          warnings: warnings,
          startedAt: started,
        );
      }
    } on _Stop catch (s) {
      sw.stop();
      final sentLikely = maybeSent || s.kind == TransportErrorKind.cancelled || s.kind == TransportErrorKind.timeout;
      return fail(
        s.kind,
        s.message,
        maybeSent:
            sentLikely &&
            s.kind != TransportErrorKind.dns &&
            s.kind != TransportErrorKind.connect &&
            s.kind != TransportErrorKind.tls,
        finalUrl: currentUri.toString(),
        hops: hops,
      );
    } on FileSystemException catch (e) {
      Logger.logs('API engine file error: ${e.message}', name: 'ApiLab');
      return fail(TransportErrorKind.fileAccess, 'File access failed: ${e.message}', maybeSent: maybeSent, hops: hops);
    } catch (e) {
      Logger.logs('API engine unexpected error: ${e.runtimeType}', name: 'ApiLab');
      return fail(
        TransportErrorKind.unknown,
        'The request failed: ${e.runtimeType}.',
        maybeSent: maybeSent,
        hops: hops,
      );
    } finally {
      timer.cancel();
      await cancelSub?.cancel();
    }
  }

  Future<(Object?, int?)> _bodyData(PreparedBody body) async {
    switch (body.kind) {
      case PreparedBodyKind.none:
        return (null, null);
      case PreparedBodyKind.text:
        final b = Uint8List.fromList(utf8.encode(body.text ?? ''));
        return (b, null);
      case PreparedBodyKind.urlencoded:
        return (Uint8List.fromList(utf8.encode(encodeFormUrlencoded(body.fields))), null);
      case PreparedBodyKind.multipart:
        final form = FormData();
        for (final f in body.fields) {
          form.fields.add(MapEntry(f.key, f.value));
        }
        for (final p in body.files) {
          form.files.add(
            MapEntry(
              p.field,
              await MultipartFile.fromFile(
                p.path,
                filename: p.fileName ?? p.path.split(RegExp(r'[/\\]')).last,
                contentType: p.contentType == null ? null : DioMediaType.parse(p.contentType!),
              ),
            ),
          );
        }
        return (form, null);
      case PreparedBodyKind.file:
        final f = File(body.filePath!);
        final len = await f.length();
        return (f.openRead(), len);
    }
  }

  /// Combines repeated header names case-insensitively, keeping the first spelling and first-seen order.
  static (Map<String, String>, List<String>) _combine(List<MapEntry<String, String>> rows) {
    final byLower = <String, String>{};
    final values = <String, List<String>>{};
    for (final r in rows) {
      final l = r.key.toLowerCase();
      byLower.putIfAbsent(l, () => r.key);
      values.putIfAbsent(l, () => []).add(r.value);
    }
    final out = <String, String>{};
    final combined = <String>[];
    values.forEach((l, v) {
      if (v.length > 1) combined.add(byLower[l]!);
      out[byLower[l]!] = v.join(l == 'cookie' ? '; ' : ', ');
    });
    return (out, combined);
  }

  static List<MapEntry<String, String>> _headersOf(Response<dynamic> r) => [
    for (final e in r.headers.map.entries)
      for (final v in e.value) MapEntry(e.key, v),
  ];

  static String? _first(List<MapEntry<String, String>> h, String name) {
    for (final e in h) {
      if (e.key.toLowerCase() == name) return e.value;
    }
    return null;
  }

  Future<_BodyRead> _readBody(
    Stream<Uint8List> stream,
    int? contentLength,
    TransferProgress? onProgress,
    void Function() onCap,
    ({bool timedOut, bool cancelled}) Function() flags,
  ) async {
    final preview = BytesBuilder(copy: false);
    var total = 0;
    IOSink? sink;
    String? path;
    try {
      await for (final chunk in stream) {
        if (total + chunk.length > diskCap) {
          final room = diskCap - total;
          if (room > 0) {
            await _toFile(chunk.sublist(0, room), preview, total, (s, p) {
              sink = s;
              path = p;
            }, sink);
            total += room;
          }
          onCap();
          break;
        }
        if (total + chunk.length <= previewCap && sink == null) {
          preview.add(chunk);
        } else {
          await _toFile(chunk, preview, total, (s, p) {
            sink = s;
            path = p;
          }, sink);
        }
        total += chunk.length;
        onProgress?.call(total, contentLength);
      }
      await sink?.flush();
      await sink?.close();
      final bytes = preview.takeBytes();
      return _BodyRead(
        bytes.length > previewCap ? Uint8List.sublistView(bytes, 0, previewCap) : bytes,
        total,
        path,
        null,
      );
    } on DioException catch (e) {
      await sink?.close();
      final f = flags();
      return _BodyRead(
        Uint8List(0),
        total,
        path,
        _classify(
          e,
          timedOut: f.timedOut,
          userCancelled: f.cancelled,
          sentHint: true,
          during: 'receiving the body ($total bytes received)',
        ),
      );
    } on FileSystemException {
      await sink?.close();
      rethrow;
    } catch (e) {
      await sink?.close();
      return _BodyRead(
        Uint8List(0),
        total,
        path,
        _Stop(TransportErrorKind.protocol, 'The connection failed while receiving the body ($total bytes received).'),
      );
    }
  }

  /// Switches to file-backed storage on first overflow: the preview bytes so far are written first so the
  /// file always contains the complete body.
  Future<void> _toFile(
    List<int> chunk,
    BytesBuilder preview,
    int total,
    void Function(IOSink, String) opened,
    IOSink? sink,
  ) async {
    var s = sink;
    if (s == null) {
      final dir = await _bodyDir();
      if (!await dir.exists()) await dir.create(recursive: true);
      final p = '${dir.path}/${Ids.uuid()}.body';
      s = File(p).openWrite();
      opened(s, p);
      s.add(preview.toBytes());
    }
    s.add(chunk);
    // Keep filling the in-memory preview up to the cap.
    final have = preview.length;
    if (have < previewCap) preview.add(chunk.length <= previewCap - have ? chunk : chunk.sublist(0, previewCap - have));
  }

  static _Stop _classify(
    DioException e, {
    required bool timedOut,
    required bool userCancelled,
    required bool sentHint,
    String? during,
  }) {
    final suffix = during == null ? '' : ' while $during';
    if (timedOut) return _Stop(TransportErrorKind.timeout, 'Timed out$suffix.');
    if (userCancelled || e.type == DioExceptionType.cancel) {
      return _Stop(TransportErrorKind.cancelled, 'Cancelled$suffix.');
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
        return _Stop(TransportErrorKind.timeout, 'Connection timed out.');
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return _Stop(TransportErrorKind.timeout, 'Timed out$suffix.');
      case DioExceptionType.badCertificate:
        return _Stop(
          TransportErrorKind.tls,
          'The server certificate was rejected. DevFriend never bypasses certificate validation.',
        );
      default:
        break;
    }
    final err = e.error;
    if (err is TlsException) {
      return _Stop(TransportErrorKind.tls, describeTlsFailure(err, e.requestOptions.uri.host));
    }
    if (err is SocketException) {
      final m = '${err.message} ${err.osError?.message ?? ''}'.toLowerCase();
      if (m.contains('failed host lookup') ||
          m.contains('no address associated') ||
          m.contains('nodename nor servname') ||
          m.contains('name or service not known') ||
          m.contains('no such host')) {
        return _Stop(TransportErrorKind.dns, 'Could not resolve the host name. Check the URL and your connection.');
      }
      if (m.contains('timed out')) return _Stop(TransportErrorKind.timeout, 'Connection timed out.');
      return _Stop(TransportErrorKind.connect, 'Could not connect: ${err.osError?.message ?? err.message}.');
    }
    if (err is FileSystemException) return _Stop(TransportErrorKind.fileAccess, 'File access failed: ${err.message}.');
    if (err is HttpException) return _Stop(TransportErrorKind.protocol, 'HTTP protocol error: ${err.message}.');
    final msg = (e.message ?? '').toLowerCase();
    if (msg.contains('failed host lookup')) return _Stop(TransportErrorKind.dns, 'Could not resolve the host name.');
    if (e.type == DioExceptionType.connectionError) {
      return _Stop(TransportErrorKind.connect, 'Could not connect${e.message == null ? '' : ': ${e.message}'}.');
    }
    return _Stop(TransportErrorKind.unknown, 'The request failed${suffix.isEmpty ? '' : suffix}.');
  }

  static void _deleteQuietly(String path) {
    try {
      File(path).deleteSync();
    } catch (_) {}
  }

  static String _mb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(bytes % (1024 * 1024) == 0 ? 0 : 1)} MB';

  static String _printable(String s) => s.replaceAll('\r', r'\r').replaceAll('\n', r'\n').replaceAll('\x00', r'\0');
}

class _BodyRead {
  _BodyRead(this.preview, this.total, this.filePath, this.error);
  final Uint8List preview;
  final int total;
  final String? filePath;
  final _Stop? error;
}
