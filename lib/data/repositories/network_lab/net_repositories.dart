import 'package:hive_ce/hive.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../domain/network_lab/bandwidth.dart';
import '../../../domain/network_lab/net_draft.dart';

/// Record helpers shared by the Network Lab repositories (brief convention: key == id, schema 1, UTC ISO timestamps).
Map<String, dynamic> _newRecord(Map<String, dynamic> body) {
  final now = DateTime.now().toUtc().toIso8601String();
  return {'id': Ids.uuid(), 'schema': 1, 'createdAt': now, 'updatedAt': now, ...body};
}

/// A saved network profile (spec NET-07). Loading a profile edits the draft; it never starts a session.
class NetProfile {
  const NetProfile({required this.id, required this.name, required this.draft, required this.createdAt, required this.updatedAt});
  final String id;
  final String name;
  final NetDraft draft;
  final DateTime createdAt;
  final DateTime updatedAt;

  static NetProfile? fromRecord(Object? key, Object? raw) {
    try {
      if (raw is! Map || raw['id'] != key || raw['name'] is! String || raw['draft'] is! Map) return null;
      final schema = raw['schema'];
      if (schema is! int || schema > 1) return null; // future schema: skip rather than misread
      return NetProfile(
        id: raw['id'] as String,
        name: raw['name'] as String,
        draft: NetDraft.fromMap(raw['draft'] as Map),
        createdAt: DateTime.parse(raw['createdAt'] as String).toUtc(),
        updatedAt: DateTime.parse(raw['updatedAt'] as String).toUtc(),
      );
    } catch (e) {
      return null;
    }
  }
}

class NetProfilesRepository {
  NetProfilesRepository(this._box);
  final Box<dynamic> _box;

  static Future<NetProfilesRepository> open() async => NetProfilesRepository(await HiveService.to.box(Boxes.networkProfiles));

  static const maxNameLength = 60;

  static String? validateName(String name) {
    final n = name.trim();
    if (n.isEmpty) return 'Enter a profile name';
    if (n.length > maxNameLength) return 'At most $maxNameLength characters';
    return null;
  }

  /// All valid profiles, most recently updated first. Corrupt records are skipped and logged.
  List<NetProfile> list() {
    final out = <NetProfile>[];
    for (final k in _box.keys) {
      final p = NetProfile.fromRecord(k, _box.get(k));
      if (p == null) {
        Logger.logs('Network profile "$k" is invalid and was skipped');
      } else {
        out.add(p);
      }
    }
    out.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return out;
  }

  NetProfile? byId(String id) => NetProfile.fromRecord(id, _box.get(id));

  Future<NetProfile> create(String name, NetDraft draft) async {
    final rec = _newRecord({'name': name.trim(), 'draft': _stored(draft, name.trim())});
    await _box.put(rec['id'], rec);
    return NetProfile.fromRecord(rec['id'], rec)!;
  }

  Future<NetProfile?> update(String id, {String? name, NetDraft? draft}) async {
    final raw = _box.get(id);
    if (raw is! Map) return null;
    final rec = Map<String, dynamic>.from(raw);
    if (name != null) rec['name'] = name.trim();
    if (draft != null) rec['draft'] = _stored(draft, rec['name'] as String);
    rec['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    await _box.put(id, rec);
    return NetProfile.fromRecord(id, rec);
  }

  Future<NetProfile?> duplicate(String id) async {
    final p = byId(id);
    if (p == null) return null;
    var name = '${p.name} copy';
    if (name.length > maxNameLength) name = name.substring(0, maxNameLength);
    return create(name, p.draft);
  }

  Future<void> delete(String id) => _box.delete(id);

  Map<String, dynamic> _stored(NetDraft d, String name) => {...d.toMap(), 'profileName': name};
}

/// One saved speed-test result (metadata only; spec §4.2 `network_history`).
class SpeedRecord {
  const SpeedRecord({
    required this.id,
    required this.at,
    required this.provider,
    required this.host,
    this.downBps,
    this.upBps,
    this.latencyMs,
    this.jitterMs,
    this.downBytes = 0,
    this.upBytes = 0,
    this.downCapped,
    this.upCapped,
    this.simulationActive = false,
    this.latencySamples = 0,
  });

  final String id;
  final DateTime at; // UTC
  final String provider;
  final String host;
  final double? downBps;
  final double? upBps;
  final double? latencyMs;
  final double? jitterMs;
  final int downBytes;
  final int upBytes;
  final String? downCapped; // 'time' | 'bytes'
  final String? upCapped;
  final bool simulationActive; // a DevFriend simulation was running (DevFriend itself is excluded: baseline)
  final int latencySamples;

  Map<String, dynamic> toBody() => {
        'provider': provider,
        'host': host,
        'downBps': downBps,
        'upBps': upBps,
        'latencyMs': latencyMs,
        'jitterMs': jitterMs,
        'downBytes': downBytes,
        'upBytes': upBytes,
        'downCapped': downCapped,
        'upCapped': upCapped,
        'simulationActive': simulationActive,
        'latencySamples': latencySamples,
      };

  static SpeedRecord? fromRecord(Object? key, Object? raw) {
    try {
      if (raw is! Map || raw['id'] != key || raw['schema'] is! int || (raw['schema'] as int) > 1) return null;
      double? d(Object? v) => v is num && v.isFinite && v >= 0 ? v.toDouble() : null;
      final r = SpeedRecord(
        id: raw['id'] as String,
        at: DateTime.parse(raw['createdAt'] as String).toUtc(),
        provider: raw['provider'] as String? ?? 'Unknown',
        host: raw['host'] as String? ?? '',
        downBps: d(raw['downBps']),
        upBps: d(raw['upBps']),
        latencyMs: d(raw['latencyMs']),
        jitterMs: d(raw['jitterMs']),
        downBytes: (raw['downBytes'] as num?)?.toInt() ?? 0,
        upBytes: (raw['upBytes'] as num?)?.toInt() ?? 0,
        downCapped: raw['downCapped'] as String?,
        upCapped: raw['upCapped'] as String?,
        simulationActive: raw['simulationActive'] == true,
        latencySamples: (raw['latencySamples'] as num?)?.toInt() ?? 0,
      );
      return r.downBps == null && r.upBps == null && r.latencyMs == null ? null : r;
    } catch (_) {
      return null;
    }
  }
}

class NetHistoryRepository {
  NetHistoryRepository(this._box);
  final Box<dynamic> _box;

  /// Spec §4.3 default retention: 100 speed-test records.
  static const maxRecords = 100;

  static Future<NetHistoryRepository> open() async => NetHistoryRepository(await HiveService.to.box(Boxes.networkHistory));

  List<SpeedRecord> list() {
    final out = <SpeedRecord>[];
    for (final k in _box.keys) {
      final r = SpeedRecord.fromRecord(k, _box.get(k));
      if (r == null) {
        Logger.logs('Speed history record "$k" is invalid and was skipped');
      } else {
        out.add(r);
      }
    }
    out.sort((a, b) => b.at.compareTo(a.at));
    return out;
  }

  /// Saves a result and trims the oldest records beyond [maxRecords].
  Future<SpeedRecord> add(SpeedRecord r) async {
    final rec = _newRecord(r.toBody());
    await _box.put(rec['id'], rec);
    final all = list();
    if (all.length > maxRecords) await _box.deleteAll(all.skip(maxRecords).map((e) => e.id));
    return SpeedRecord.fromRecord(rec['id'], rec)!;
  }

  Future<void> delete(String id) => _box.delete(id);
  Future<void> clear() => _box.clear();
}

/// Non-record Network Lab preferences in the shared `tool_preferences` box (keys prefixed `net.`).
class NetPrefs {
  NetPrefs(this._box);
  final Box<dynamic> _box;

  static Future<NetPrefs> open() async => NetPrefs(await HiveService.to.box(Boxes.toolPreferences));

  static const _draft = 'net.draft';
  static const _baseline = 'net.baseline';
  static const _session = 'net.lastSession';
  static const _maxSeconds = 'net.speedtest.maxSeconds';
  static const _maxMb = 'net.speedtest.maxMB';

  NetDraft loadDraft() {
    final raw = _box.get(_draft);
    if (raw is Map) {
      try {
        return NetDraft.fromMap(raw);
      } catch (e) {
        Logger.logs('Network draft could not be read: $e');
      }
    }
    return NetDraft.defaults;
  }

  Future<void> saveDraft(NetDraft d) => _box.put(_draft, d.toMap());

  SpeedBaseline? loadBaseline() => SpeedBaseline.fromMap(_box.get(_baseline));
  Future<void> saveBaseline(SpeedBaseline? b) => b == null ? _box.delete(_baseline) : _box.put(_baseline, b.toMap());

  /// Marker of a session DevFriend started and has not stopped (used to detect an interruption after
  /// process death). Never used to claim Running.
  Map<String, dynamic>? loadSessionMarker() {
    final raw = _box.get(_session);
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  Future<void> saveSessionMarker(Map<String, dynamic>? m) => m == null ? _box.delete(_session) : _box.put(_session, m);

  int get maxSeconds => (_box.get(_maxSeconds) as num?)?.toInt().clamp(3, 30) ?? 10;
  int get maxMb => (_box.get(_maxMb) as num?)?.toInt().clamp(1, 100) ?? 25;
  Future<void> saveLimits({required int seconds, required int mb}) async {
    await _box.put(_maxSeconds, seconds.clamp(3, 30));
    await _box.put(_maxMb, mb.clamp(1, 100));
  }
}
