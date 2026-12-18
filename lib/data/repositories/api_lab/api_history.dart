import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';

import '../../../app/service/data_events.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../domain/api_lab/http_types.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/request_builder.dart' show isSensitiveHeader, redactUrl;
import '../../../domain/api_lab/runner.dart';

/// Retention defaults (spec §4.3): API history 200 records / 30 days, whichever is reached first; runner
/// summaries 20.
const int historyMaxEntries = 200;
const Duration historyMaxAge = Duration(days: 30);
const int runnerMaxRuns = 20;

/// Saved responses keep at most the in-memory preview (2 MB) of the body in the encrypted box.
const int savedBodyCap = 2 * 1024 * 1024;

/// One redacted history record: metadata only, never the body, headers or resolved variable values.
class HistoryEntry {
  HistoryEntry({
    String? id,
    this.requestId,
    this.collectionId,
    required this.name,
    required this.method,
    required this.url,
    this.status,
    this.reason,
    this.durationMs = 0,
    this.bodyBytes = 0,
    this.errorKind,
    String? createdAt,
  })  : id = id ?? Ids.uuid(),
        createdAt = createdAt ?? nowIso();

  final String id;
  final String? requestId;
  final String? collectionId;
  final String name;
  final String method;

  /// Redacted URL (no userinfo, sensitive query values replaced).
  final String url;
  final int? status;
  final String? reason;
  final int durationMs;
  final int bodyBytes;

  /// [TransportErrorKind] name for transport failures.
  final String? errorKind;
  final String createdAt;

  DateTime get created => DateTime.tryParse(createdAt)?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  String get statusLabel {
    if (status != null) return '$status${reason == null || reason!.isEmpty ? '' : ' $reason'}';
    final k = TransportErrorKind.values.firstWhereOrNull((e) => e.name == errorKind);
    return k == null ? 'Failed' : transportErrorLabel(k);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'schema': apiRecordSchema,
        'requestId': requestId,
        'collectionId': collectionId,
        'name': name,
        'method': method,
        'url': url,
        'status': status,
        if (reason != null) 'reason': reason,
        'durationMs': durationMs,
        'bodyBytes': bodyBytes,
        if (errorKind != null) 'errorKind': errorKind,
        'createdAt': createdAt,
        'updatedAt': createdAt,
      };

  factory HistoryEntry.fromJson(Map<String, dynamic> m) => HistoryEntry(
        id: str(m['id']),
        requestId: strOrNull(m['requestId']),
        collectionId: strOrNull(m['collectionId']),
        name: str(m['name'], 'Request'),
        method: str(m['method'], 'GET'),
        url: str(m['url']),
        status: m['status'] is num ? (m['status'] as num).toInt() : null,
        reason: strOrNull(m['reason']),
        durationMs: m['durationMs'] is num ? (m['durationMs'] as num).toInt() : 0,
        bodyBytes: m['bodyBytes'] is num ? (m['bodyBytes'] as num).toInt() : 0,
        errorKind: strOrNull(m['errorKind']),
        createdAt: strOrNull(m['createdAt']),
      );

  /// Builds the redacted record of one execution.
  factory HistoryEntry.of(ApiRequest request, ApiResponseData r) => HistoryEntry(
        requestId: request.id,
        collectionId: request.collectionId,
        name: request.name,
        method: r.method,
        url: redactUrl(r.requestUrl),
        status: r.status,
        reason: r.reason,
        durationMs: r.elapsed.inMilliseconds,
        bodyBytes: r.bodyBytes,
        errorKind: r.errorKind?.name,
      );
}

/// An explicitly saved response (spec §9.7: "Save Response requires explicit action").
class SavedResponse {
  SavedResponse({
    String? id,
    this.requestId,
    required this.name,
    required this.method,
    required this.url,
    this.status,
    this.reason,
    this.headers = const [],
    Uint8List? body,
    this.totalBytes = 0,
    this.truncated = false,
    this.contentType,
    this.elapsedMs = 0,
    String? createdAt,
  })  : id = id ?? Ids.uuid(),
        body = body ?? Uint8List(0),
        createdAt = createdAt ?? nowIso();

  final String id;
  final String? requestId;
  final String name;
  final String method;
  final String url;
  final int? status;
  final String? reason;
  final List<MapEntry<String, String>> headers;
  final Uint8List body;
  final int totalBytes;

  /// The stored body is shorter than [totalBytes] (preview cap).
  final bool truncated;
  final String? contentType;
  final int elapsedMs;
  final String createdAt;

  DateTime get created => DateTime.tryParse(createdAt)?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  Map<String, dynamic> toJson() => {
        'id': id,
        'schema': apiRecordSchema,
        'requestId': requestId,
        'name': name,
        'method': method,
        'url': url,
        'status': status,
        if (reason != null) 'reason': reason,
        'headers': [for (final h in headers) [h.key, h.value]],
        'body': base64Encode(body),
        'totalBytes': totalBytes,
        'truncated': truncated,
        if (contentType != null) 'contentType': contentType,
        'elapsedMs': elapsedMs,
        'createdAt': createdAt,
        'updatedAt': createdAt,
      };

  factory SavedResponse.fromJson(Map<String, dynamic> m) {
    Uint8List body;
    try {
      body = base64Decode(str(m['body']));
    } catch (_) {
      body = Uint8List(0);
    }
    return SavedResponse(
      id: str(m['id']),
      requestId: strOrNull(m['requestId']),
      name: str(m['name'], 'Response'),
      method: str(m['method'], 'GET'),
      url: str(m['url']),
      status: m['status'] is num ? (m['status'] as num).toInt() : null,
      reason: strOrNull(m['reason']),
      headers: [
        for (final h in jsonList(m['headers']))
          if (h is List && h.length == 2) MapEntry(str(h[0]), str(h[1])),
      ],
      body: body,
      totalBytes: m['totalBytes'] is num ? (m['totalBytes'] as num).toInt() : body.length,
      truncated: boolOf(m['truncated']),
      contentType: strOrNull(m['contentType']),
      elapsedMs: m['elapsedMs'] is num ? (m['elapsedMs'] as num).toInt() : 0,
      createdAt: strOrNull(m['createdAt']),
    );
  }

  /// Snapshot of a live response. Request-side secrets are never part of a response; response headers are
  /// kept as received because the user explicitly chose to save them (encrypted box).
  factory SavedResponse.of(String name, String? requestId, ApiResponseData r) {
    final preview = r.bodyPreview;
    final body = preview.length > savedBodyCap ? Uint8List.sublistView(preview, 0, savedBodyCap) : preview;
    return SavedResponse(
      requestId: requestId,
      name: name,
      method: r.method,
      url: redactUrl(r.finalUrl),
      status: r.status,
      reason: r.reason,
      headers: r.headers,
      body: Uint8List.fromList(body),
      totalBytes: r.bodyBytes,
      truncated: r.previewTruncated || body.length < r.bodyBytes,
      contentType: r.contentType,
      elapsedMs: r.elapsed.inMilliseconds,
    );
  }

  /// Rebuilds response data for the response viewer.
  ApiResponseData toResponseData() => ApiResponseData(
        status: status,
        reason: reason,
        headers: headers,
        bodyPreview: body,
        bodyBytes: totalBytes,
        previewTruncated: truncated,
        elapsed: Duration(milliseconds: elapsedMs),
        requestUrl: url,
        method: method,
        startedAt: created,
      );
}

/// A stored runner summary.
class RunnerRun {
  RunnerRun({String? id, required this.name, required this.summary, String? createdAt})
      : id = id ?? Ids.uuid(),
        createdAt = createdAt ?? nowIso();
  final String id;
  final String name;
  final RunnerSummary summary;
  final String createdAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'schema': apiRecordSchema,
        'name': name,
        'summary': summary.toJson(),
        'createdAt': createdAt,
        'updatedAt': createdAt,
      };

  factory RunnerRun.fromJson(Map<String, dynamic> m) => RunnerRun(
        id: str(m['id']),
        name: str(m['name'], 'Run'),
        summary: RunnerSummary.fromJson(jsonMap(m['summary'])),
        createdAt: strOrNull(m['createdAt']),
      );
}

/// Persistence for API history, saved responses and runner summaries (encrypted `api_history`,
/// `api_saved_responses`, `api_runner_runs` boxes). Opened lazily on first use.
class ApiHistoryStore extends GetxService {
  static ApiHistoryStore get to => Get.find();

  final revision = 0.obs;
  Completer<void>? _loading;
  StreamSubscription<Set<String>>? _sub;

  late Box<dynamic> _history;
  late Box<dynamic> _saved;
  late Box<dynamic> _runs;

  final List<HistoryEntry> _h = [];
  final List<SavedResponse> _s = [];
  final List<RunnerRun> _r = [];

  static const boxes = [Boxes.apiHistory, Boxes.apiSavedResponses, Boxes.apiRunnerRuns];

  @override
  void onInit() {
    super.onInit();
    _sub = DataEvents.changes.listen((b) {
      if (b.any(boxes.contains)) {
        _loading = null;
        ensureLoaded();
      }
    });
  }

  @override
  void onClose() {
    _sub?.cancel();
    super.onClose();
  }

  Future<void> ensureLoaded() {
    final l = _loading;
    if (l != null) return l.future;
    final c = _loading = Completer<void>();
    _load().then(c.complete, onError: (Object e, StackTrace _) {
      Logger.logs('ApiHistoryStore load failed: $e');
      c.complete();
    });
    return c.future;
  }

  Future<void> _load() async {
    final hs = HiveService.to;
    _history = await hs.box(Boxes.apiHistory);
    _saved = await hs.box(Boxes.apiSavedResponses);
    _runs = await hs.box(Boxes.apiRunnerRuns);
    _h
      ..clear()
      ..addAll(_read(_history, HistoryEntry.fromJson));
    _s
      ..clear()
      ..addAll(_read(_saved, SavedResponse.fromJson));
    _r
      ..clear()
      ..addAll(_read(_runs, RunnerRun.fromJson));
    _h.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _s.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _r.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    await _pruneHistory();
    revision.value++;
  }

  List<T> _read<T>(Box<dynamic> box, T Function(Map<String, dynamic>) decode) {
    final out = <T>[];
    for (final k in box.keys) {
      try {
        final raw = box.get(k);
        if (raw is! Map) throw const FormatException('not a map');
        final m = jsonMap(raw);
        if (m['schema'] is num && (m['schema'] as num) > apiRecordSchema) throw const FormatException('newer schema');
        out.add(decode(m));
      } catch (e) {
        Logger.logs('Skipped corrupt API record ${box.name}/$k: $e');
      }
    }
    return out;
  }

  List<HistoryEntry> get history => List.unmodifiable(_h);
  List<SavedResponse> get savedResponses => List.unmodifiable(_s);
  List<RunnerRun> get runs => List.unmodifiable(_r);

  SavedResponse? saved(String id) => _s.firstWhereOrNull((s) => s.id == id);

  // ─────────────────────────────────────────── history

  Future<void> record(HistoryEntry e) async {
    await ensureLoaded();
    _h.insert(0, e);
    await _history.put(e.id, e.toJson());
    await _pruneHistory();
    revision.value++;
  }

  /// Applies the retention rule: entries older than 30 days, then everything beyond the newest 200.
  Future<void> _pruneHistory({DateTime? now}) async {
    final cutoff = (now ?? DateTime.now().toUtc()).subtract(historyMaxAge);
    final remove = <String>[];
    _h.removeWhere((e) {
      final old = e.created.isBefore(cutoff);
      if (old) remove.add(e.id);
      return old;
    });
    if (_h.length > historyMaxEntries) {
      remove.addAll(_h.skip(historyMaxEntries).map((e) => e.id));
      _h.removeRange(historyMaxEntries, _h.length);
    }
    if (remove.isNotEmpty) await _history.deleteAll(remove);
  }

  Future<void> deleteHistory(String id) async {
    await ensureLoaded();
    _h.removeWhere((e) => e.id == id);
    await _history.delete(id);
    revision.value++;
  }

  Future<void> clearHistory() async {
    await ensureLoaded();
    _h.clear();
    await _history.clear();
    revision.value++;
  }

  // ─────────────────────────────────────────── saved responses

  Future<SavedResponse> saveResponse(SavedResponse s) async {
    await ensureLoaded();
    _s.insert(0, s);
    await _saved.put(s.id, s.toJson());
    revision.value++;
    return s;
  }

  Future<void> deleteSaved(String id) async {
    await ensureLoaded();
    _s.removeWhere((e) => e.id == id);
    await _saved.delete(id);
    revision.value++;
  }

  // ─────────────────────────────────────────── runner summaries

  Future<RunnerRun> saveRun(String name, RunnerSummary summary) async {
    await ensureLoaded();
    final run = RunnerRun(name: name, summary: summary);
    _r.insert(0, run);
    await _runs.put(run.id, run.toJson());
    if (_r.length > runnerMaxRuns) {
      final drop = _r.skip(runnerMaxRuns).map((r) => r.id).toList();
      _r.removeRange(runnerMaxRuns, _r.length);
      await _runs.deleteAll(drop);
    }
    revision.value++;
    return run;
  }

  /// Replaces the summary of a stored run (a run is stored as "interrupted" when it starts, so a run the OS
  /// killed is shown as incomplete, never resumed).
  Future<void> updateRun(String id, RunnerSummary summary) async {
    await ensureLoaded();
    final i = _r.indexWhere((r) => r.id == id);
    if (i < 0) return;
    final run = RunnerRun(id: id, name: _r[i].name, summary: summary, createdAt: _r[i].createdAt);
    _r[i] = run;
    await _runs.put(id, run.toJson());
    revision.value++;
  }

  Future<void> deleteRun(String id) async {
    await ensureLoaded();
    _r.removeWhere((e) => e.id == id);
    await _runs.delete(id);
    revision.value++;
  }

  Future<void> clearRuns() async {
    await ensureLoaded();
    _r.clear();
    await _runs.clear();
    revision.value++;
  }
}

/// Masks sensitive response header values for display/share unless revealed.
String maskedHeaderValue(String name, String value) => isSensitiveHeader(name) || name.toLowerCase() == 'set-cookie' ? secretHint(value) : value;
