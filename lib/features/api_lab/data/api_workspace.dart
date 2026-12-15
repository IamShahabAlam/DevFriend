import 'dart:async';
import 'dart:io';

import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/data_events.dart';
import '../../../core/services/logger.dart';
import '../../../core/storage/cache_field.dart';
import '../../../core/storage/hive_service.dart';
import '../../../core/storage/secure_store.dart';
import '../../../core/utils/ids.dart';
import '../engine/oauth2.dart';
import '../logic/import_sources.dart';
import '../logic/import_types.dart';
import '../logic/model.dart';
import 'api_secrets.dart';

/// A search hit over the request index.
class RequestHit {
  const RequestHit(this.request, this.breadcrumb);
  final ApiRequest request;
  final String breadcrumb;
}

/// A child of a collection/folder in display order.
class TreeChild {
  const TreeChild.folder(ApiFolder this.folder) : request = null;
  const TreeChild.request(ApiRequest this.request) : folder = null;
  final ApiFolder? folder;
  final ApiRequest? request;
  double get order => folder?.order ?? request!.order;
  String get id => folder?.id ?? request!.id;
}

/// Hydrated (secrets loaded) inheritance chain of a request: what the preparer and scripts need.
class RequestChain {
  const RequestChain({this.collection, this.folders = const []});
  final ApiCollection? collection;
  final List<ApiFolder> folders; // outer -> inner
}

enum ConflictChoice { keepBoth, replace, skip }

String conflictChoiceLabel(ConflictChoice c) => switch (c) {
      ConflictChoice.keepBoth => 'Keep both',
      ConflictChoice.replace => 'Replace',
      ConflictChoice.skip => 'Skip',
    };

/// Globals conflicts are grouped (spec §9.4): keep existing values, replace them, or skip the file.
enum GlobalsChoice { mergeKeepExisting, replaceConflicting, skip }

/// One importable item with the user's choices.
class ImportPlanItem {
  ImportPlanItem(this.source, {this.conflictId, this.conflictReason}) : choice = ConflictChoice.keepBoth;
  final ParsedSource source;
  bool selected = true;
  ConflictChoice choice;

  /// Existing collection/environment that matches by source id or content hash.
  final String? conflictId;
  final String? conflictReason;

  String get title => source.collection?.collection.name ?? source.environment?.environment.name ?? source.fileName;
}

class ImportResult {
  int collections = 0;
  int folders = 0;
  int requests = 0;
  int environments = 0;
  int globals = 0;
  int replaced = 0;
  int skipped = 0;
}

/// API Lab persistence + in-memory index over the encrypted `api_*` boxes. Opened lazily on first use.
class ApiWorkspace extends GetxService {
  ApiWorkspace({SecureStore? secureStore}) : _secureOverride = secureStore;

  static ApiWorkspace get to => Get.find();

  final SecureStore? _secureOverride;
  late final ApiSecrets secrets = ApiSecrets(_secureOverride ?? HiveService.to.secure);
  late final OAuthTokenStore tokens = OAuthTokenStore(_secureOverride ?? HiveService.to.secure);

  /// Increments on every change; views observe it.
  final revision = 0.obs;
  final loading = false.obs;
  final loadError = RxnString();

  Completer<void>? _loading;
  StreamSubscription<Set<String>>? _dataSub;

  late Box<dynamic> _collections;
  late Box<dynamic> _folders;
  late Box<dynamic> _requests;
  late Box<dynamic> _envs;
  late Box<dynamic> _globals;
  late Box<dynamic> _drafts;

  final Map<String, ApiCollection> _c = {};
  final Map<String, ApiFolder> _f = {};
  final Map<String, ApiRequest> _r = {};
  final Map<String, ApiEnvironment> _e = {};
  ApiEnvironment? _g;
  Map<String, String>? _haystack;

  late CacheField<String> activeEnvironmentId;
  late CacheField<List<String>> recentIds;
  late CacheField<bool> cookiesEnabled;
  late CacheField<bool> historyEnabled;
  String? _docsDir;

  static const _journalKey = 'api.importJournal';
  static const apiBoxes = [Boxes.apiCollections, Boxes.apiFolders, Boxes.apiRequests, Boxes.apiEnvironments, Boxes.apiGlobals, Boxes.apiDrafts];

  bool get isLoaded => _loading?.isCompleted == true && loadError.value == null;

  @override
  void onInit() {
    super.onInit();
    _dataSub = DataEvents.changes.listen((boxes) {
      if (boxes.any((b) => b.startsWith('api_') || b == Boxes.toolPreferences)) reload();
    });
  }

  @override
  void onClose() {
    _dataSub?.cancel();
    super.onClose();
  }

  /// Drops the in-memory index and loads again (after a backup restore / module reset).
  Future<void> reload() async {
    _loading = null;
    await ensureLoaded();
  }

  Future<void> ensureLoaded() {
    final l = _loading;
    if (l != null) return l.future;
    final c = _loading = Completer<void>();
    _load().then(c.complete, onError: (Object e, StackTrace s) {
      loadError.value = 'API Lab data could not be opened: $e';
      Logger.logs('ApiWorkspace load failed: $e');
      c.complete();
    });
    return c.future;
  }

  Future<void> _load() async {
    loading.value = true;
    try {
      loadError.value = null;
      final hs = HiveService.to;
      _collections = await hs.box(Boxes.apiCollections);
      _folders = await hs.box(Boxes.apiFolders);
      _requests = await hs.box(Boxes.apiRequests);
      _envs = await hs.box(Boxes.apiEnvironments);
      _globals = await hs.box(Boxes.apiGlobals);
      _drafts = await hs.box(Boxes.apiDrafts);
      await hs.box(Boxes.toolPreferences);
      activeEnvironmentId = CacheField<String>('api.activeEnvironment', '', boxName: Boxes.toolPreferences);
      recentIds = CacheField<List<String>>('api.recentRequests', const [], boxName: Boxes.toolPreferences);
      cookiesEnabled = CacheField<bool>('api.cookieJarEnabled', false, boxName: Boxes.toolPreferences);
      historyEnabled = CacheField<bool>('api.historyEnabled', true, boxName: Boxes.toolPreferences);
      await _recoverJournal();
      _c.clear();
      _f.clear();
      _r.clear();
      _e.clear();
      _g = null;
      _readAll(_collections, (m) => ApiCollection.fromJson(m), (x) => _c[x.id] = x);
      _readAll(_folders, (m) => ApiFolder.fromJson(m), (x) => _f[x.id] = x);
      _readAll(_requests, (m) => ApiRequest.fromJson(m), (x) => _r[x.id] = x);
      _readAll(_envs, (m) => ApiEnvironment.fromJson(m), (x) => _e[x.id] = x);
      _readAll(_globals, (m) => ApiEnvironment.fromJson(m), (x) => _g ??= x);
      for (final env in [..._e.values, ?_g]) {
        await secrets.hydrateVariables(env.variables);
      }
      try {
        _docsDir = (await getApplicationDocumentsDirectory()).path;
      } catch (_) {
        _docsDir = null;
      }
      unawaited(_cleanBodyTemp());
      _touch();
    } finally {
      loading.value = false;
    }
  }

  void _readAll<T>(Box<dynamic> box, T Function(Map<String, dynamic>) decode, void Function(T) put) {
    for (final key in box.keys) {
      try {
        final raw = box.get(key);
        if (raw is! Map) throw const FormatException('not a map');
        final m = jsonMap(raw);
        final schema = m['schema'];
        if (schema is num && schema > apiRecordSchema) throw FormatException('newer schema $schema');
        put(decode(m));
      } catch (e) {
        Logger.logs('Skipped corrupt API record ${box.name}/$key: $e');
      }
    }
  }

  Future<void> _cleanBodyTemp() async {
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/api_bodies');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  void _touch() {
    _haystack = null;
    revision.value++;
  }

  // ───────────────────────────────────────────────────────── reading

  List<ApiCollection> get collections => _c.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  ApiCollection? collection(String? id) => id == null ? null : _c[id];
  ApiFolder? folder(String? id) => id == null ? null : _f[id];
  ApiRequest? request(String? id) => id == null ? null : _r[id];
  Iterable<ApiRequest> get allRequests => _r.values;
  Iterable<ApiFolder> get allFolders => _f.values;

  List<TreeChild> children(String collectionId, String? parentId) {
    final out = <TreeChild>[
      for (final f in _f.values)
        if (f.collectionId == collectionId && f.parentId == parentId) TreeChild.folder(f),
      for (final r in _r.values)
        if (r.collectionId == collectionId && r.folderId == parentId) TreeChild.request(r),
    ];
    out.sort((a, b) => a.order.compareTo(b.order));
    return out;
  }

  /// Folders from the collection root down to [folderId] (outer -> inner).
  List<ApiFolder> folderChain(String? folderId) {
    final out = <ApiFolder>[];
    var id = folderId;
    final seen = <String>{};
    while (id != null && seen.add(id)) {
      final f = _f[id];
      if (f == null) break;
      out.insert(0, f);
      id = f.parentId;
    }
    return out;
  }

  String breadcrumbOf(String? collectionId, String? folderId) {
    final c = _c[collectionId];
    final parts = [if (c != null) c.name, for (final f in folderChain(folderId)) f.name];
    return parts.join(' / ');
  }

  String breadcrumb(ApiRequest r) => r.collectionId == null ? 'Unsaved request' : breadcrumbOf(r.collectionId, r.folderId);

  int requestCount(String collectionId, {String? folderId}) {
    if (folderId == null) return _r.values.where((r) => r.collectionId == collectionId).length;
    final ids = {folderId, ...descendantFolderIds(folderId)};
    return _r.values.where((r) => ids.contains(r.folderId)).length;
  }

  int folderCount(String collectionId) => _f.values.where((f) => f.collectionId == collectionId).length;

  Set<String> descendantFolderIds(String folderId) {
    final out = <String>{};
    final queue = [folderId];
    while (queue.isNotEmpty) {
      final id = queue.removeLast();
      for (final f in _f.values) {
        if (f.parentId == id && out.add(f.id)) queue.add(f.id);
      }
    }
    return out;
  }

  /// Local search over name, method, raw URL, collection and folder names (spec §9.3). Every
  /// whitespace-separated term must match.
  List<RequestHit> search(String query, {String? method, int limit = 200}) {
    final terms = query.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final hay = _haystack ??= {for (final r in _r.values) r.id: '${r.name}\n${r.method}\n${r.rawUrl}\n${breadcrumb(r)}'.toLowerCase()};
    final hits = <(int, ApiRequest)>[];
    for (final r in _r.values) {
      if (method != null && r.method != method) continue;
      final h = hay[r.id] ?? '';
      if (!terms.every(h.contains)) continue;
      final name = r.name.toLowerCase();
      final score = terms.isEmpty ? 3 : (name.startsWith(terms.first) ? 0 : (terms.every(name.contains) ? 1 : 2));
      hits.add((score, r));
    }
    hits.sort((a, b) {
      final s = a.$1.compareTo(b.$1);
      return s != 0 ? s : a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase());
    });
    return [for (final h in hits.take(limit)) RequestHit(h.$2, breadcrumb(h.$2))];
  }

  List<ApiRequest> get favorites => _r.values.where((r) => r.favorite).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  List<ApiRequest> get recents => [for (final id in recentIds.value) ?_r[id]];

  // ───────────────────────────────────────────────────────── environments

  List<ApiEnvironment> get environments => _e.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  ApiEnvironment? get activeEnvironment => _e[activeEnvironmentId.value];

  ApiEnvironment get globals => _g ??= ApiEnvironment(name: 'Globals', kind: 'globals');

  ApiEnvironment? environment(String? id) => id == null ? null : _e[id];

  Future<void> setActiveEnvironment(String? id) async {
    await activeEnvironmentId.save(id ?? '');
    _touch();
  }

  Future<void> saveEnvironment(ApiEnvironment env) async {
    env.updatedAt = nowIso();
    await secrets.persistVariables(env.variables);
    if (env.isGlobals) {
      _g = env;
      await _globals.put(env.id, env.toJson());
    } else {
      _e[env.id] = env;
      await _envs.put(env.id, env.toJson());
    }
    _touch();
  }

  Future<void> deleteEnvironment(String id) async {
    final env = _e.remove(id);
    if (env == null) return;
    await secrets.deleteVariables(env.variables);
    await _envs.delete(id);
    if (activeEnvironmentId.value == id) await activeEnvironmentId.save('');
    _touch();
  }

  /// Applies committed script changes to a persistent scope (spec §9.8). Unset removes the entry.
  Future<void> applyVariableChanges(ApiEnvironment env, Map<String, String?> changes) async {
    if (changes.isEmpty) return;
    for (final e in changes.entries) {
      final idx = env.variables.lastIndexWhere((v) => v.key == e.key && v.enabled);
      if (e.value == null) {
        if (idx >= 0) env.variables.removeAt(idx);
      } else if (idx >= 0) {
        env.variables[idx]
          ..value = e.value!
          ..secretMissing = false;
      } else {
        env.variables.add(VariableEntry(key: e.key, value: e.value!));
      }
    }
    await saveEnvironment(env);
  }

  Future<void> applyCollectionVariableChanges(String collectionId, Map<String, String?> changes) async {
    final c = _c[collectionId];
    if (c == null || changes.isEmpty) return;
    final copy = await hydratedCollection(collectionId);
    if (copy == null) return;
    for (final e in changes.entries) {
      final idx = copy.variables.lastIndexWhere((v) => v.key == e.key && v.enabled);
      if (e.value == null) {
        if (idx >= 0) copy.variables.removeAt(idx);
      } else if (idx >= 0) {
        copy.variables[idx]
          ..value = e.value!
          ..secretMissing = false;
      } else {
        copy.variables.add(VariableEntry(key: e.key, value: e.value!));
      }
    }
    await saveCollection(copy);
  }

  // ───────────────────────────────────────────────────────── hydration

  Future<ApiCollection?> hydratedCollection(String? id) async {
    final c = _c[id];
    if (c == null) return null;
    final copy = c.copy();
    await secrets.hydrateVariables(copy.variables);
    await secrets.hydrateAuth(copy.auth);
    return copy;
  }

  Future<ApiFolder?> hydratedFolder(String id) async {
    final f = _f[id];
    if (f == null) return null;
    final copy = f.copy();
    await secrets.hydrateAuth(copy.auth);
    return copy;
  }

  /// A copy of the saved request with secrets loaded (for editing / sending).
  Future<ApiRequest?> hydratedRequest(String id) async {
    final r = _r[id];
    if (r == null) return null;
    final copy = r.copy();
    await secrets.hydrateAuth(copy.auth);
    return copy;
  }

  Future<RequestChain> chainFor(ApiRequest r) async {
    if (r.collectionId == null) return const RequestChain();
    final folders = <ApiFolder>[];
    for (final f in folderChain(r.folderId)) {
      final h = await hydratedFolder(f.id);
      if (h != null) folders.add(h);
    }
    return RequestChain(collection: await hydratedCollection(r.collectionId), folders: folders);
  }

  /// Absolute path of a stored file reference (relative to the documents directory), if it exists.
  String? resolveFile(String fileRef) {
    final d = _docsDir;
    if (d == null || fileRef.contains('..')) return null;
    final p = '$d/$fileRef';
    return File(p).existsSync() ? p : null;
  }

  /// Copies a user-picked file into app-private storage and returns its relative reference.
  Future<String> importFile(String sourcePath, String fileName) async {
    final d = _docsDir ?? (await getApplicationDocumentsDirectory()).path;
    _docsDir = d;
    final safe = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final rel = 'api_files/${Ids.uuid()}-$safe';
    final target = File('$d/$rel');
    await target.parent.create(recursive: true);
    await File(sourcePath).copy(target.path);
    return rel;
  }

  // ───────────────────────────────────────────────────────── writing

  double _nextOrder(String collectionId, String? parentId) {
    final kids = children(collectionId, parentId);
    return kids.isEmpty ? 0 : kids.last.order + 1;
  }

  Future<ApiCollection> createCollection(String name) async {
    final c = ApiCollection(name: name.trim().isEmpty ? 'New collection' : name.trim(), scriptsEnabled: true);
    await saveCollection(c);
    return c;
  }

  Future<void> saveCollection(ApiCollection c) async {
    c.updatedAt = nowIso();
    await secrets.persistAuth(c.auth);
    await secrets.persistVariables(c.variables);
    final stored = c.copy();
    await _collections.put(c.id, stored.toJson());
    _c[c.id] = ApiCollection.fromJson(stored.toJson());
    _touch();
  }

  Future<ApiFolder> createFolder(String collectionId, String? parentId, String name) async {
    final f = ApiFolder(collectionId: collectionId, parentId: parentId, name: name.trim().isEmpty ? 'New folder' : name.trim(), order: _nextOrder(collectionId, parentId));
    await saveFolder(f);
    return f;
  }

  Future<void> saveFolder(ApiFolder f) async {
    f.updatedAt = nowIso();
    await secrets.persistAuth(f.auth);
    await _folders.put(f.id, f.toJson());
    _f[f.id] = ApiFolder.fromJson(f.toJson());
    _touch();
  }

  /// Saves the request definition (explicit Save). A new request without a collection is stored as
  /// standalone only when [collectionId] is given; otherwise it is placed in that collection/folder.
  Future<ApiRequest> saveRequest(ApiRequest r) async {
    if (r.collectionId != null && !_r.containsKey(r.id)) r.order = _nextOrder(r.collectionId!, r.folderId);
    r.updatedAt = nowIso();
    await secrets.persistAuth(r.auth);
    await _requests.put(r.id, r.toJson());
    _r[r.id] = ApiRequest.fromJson(r.toJson());
    _touch();
    return r;
  }

  Future<void> _deleteRequestRecord(String id) async {
    final r = _r.remove(id);
    if (r == null) return;
    await secrets.deleteAuth(r.auth);
    await tokens.delete(id);
    await _requests.delete(id);
  }

  Future<void> deleteRequest(String id) async {
    await _deleteRequestRecord(id);
    await recentIds.save(recentIds.value.where((x) => x != id).toList());
    _touch();
  }

  Future<void> deleteFolder(String id) async {
    final ids = {id, ...descendantFolderIds(id)};
    for (final r in _r.values.where((r) => ids.contains(r.folderId)).toList()) {
      await _deleteRequestRecord(r.id);
    }
    for (final fid in ids) {
      final f = _f.remove(fid);
      if (f != null) {
        await secrets.deleteAuth(f.auth);
        await tokens.delete(fid);
        await _folders.delete(fid);
      }
    }
    _touch();
  }

  Future<void> deleteCollection(String id) async {
    for (final r in _r.values.where((r) => r.collectionId == id).toList()) {
      await _deleteRequestRecord(r.id);
    }
    for (final f in _f.values.where((f) => f.collectionId == id).toList()) {
      _f.remove(f.id);
      await secrets.deleteAuth(f.auth);
      await tokens.delete(f.id);
      await _folders.delete(f.id);
    }
    final c = _c.remove(id);
    if (c != null) {
      await secrets.deleteAuth(c.auth);
      await secrets.deleteVariables(c.variables);
      await tokens.delete(id);
      await _collections.delete(id);
    }
    _touch();
  }

  Future<ApiRequest?> duplicateRequest(String id) async {
    final src = await hydratedRequest(id);
    if (src == null) return null;
    final copy = src.copy()
      ..id = Ids.uuid()
      ..name = '${src.name} copy'
      ..favorite = false
      ..createdAt = nowIso();
    copy.auth?.secretRefs.clear();
    copy.order = src.order + 0.5;
    await saveRequest(copy);
    await _renumber(copy.collectionId!, copy.folderId);
    return copy;
  }

  /// Duplicates a folder subtree inside the same parent.
  Future<void> duplicateFolder(String id) async {
    final f = _f[id];
    if (f == null) return;
    await _copyFolderTree(f, f.collectionId, f.parentId, '${f.name} copy', f.order + 0.5);
    await _renumber(f.collectionId, f.parentId);
  }

  Future<void> _copyFolderTree(ApiFolder src, String collectionId, String? parentId, String name, double order) async {
    final h = await hydratedFolder(src.id);
    final nf = h!.copy()
      ..id = Ids.uuid()
      ..collectionId = collectionId
      ..parentId = parentId
      ..name = name
      ..order = order;
    nf.auth?.secretRefs.clear();
    await saveFolder(nf);
    for (final child in children(src.collectionId, src.id)) {
      if (child.folder != null) {
        await _copyFolderTree(child.folder!, collectionId, nf.id, child.folder!.name, child.order);
      } else {
        final r = (await hydratedRequest(child.request!.id))!.copy()
          ..id = Ids.uuid()
          ..collectionId = collectionId
          ..folderId = nf.id
          ..favorite = false;
        r.auth?.secretRefs.clear();
        await secrets.persistAuth(r.auth);
        await _requests.put(r.id, r.toJson());
        _r[r.id] = ApiRequest.fromJson(r.toJson());
      }
    }
  }

  Future<ApiCollection?> duplicateCollection(String id) async {
    final src = await hydratedCollection(id);
    if (src == null) return null;
    final nc = src.copy()
      ..id = Ids.uuid()
      ..name = '${src.name} copy'
      ..sourceId = null
      ..contentHash = null;
    nc.auth?.secretRefs.clear();
    for (final v in nc.variables) {
      v.secretRef = null;
    }
    await saveCollection(nc);
    for (final child in children(id, null)) {
      if (child.folder != null) {
        await _copyFolderTree(child.folder!, nc.id, null, child.folder!.name, child.order);
      } else {
        final r = (await hydratedRequest(child.request!.id))!.copy()
          ..id = Ids.uuid()
          ..collectionId = nc.id
          ..favorite = false;
        r.auth?.secretRefs.clear();
        await secrets.persistAuth(r.auth);
        await _requests.put(r.id, r.toJson());
        _r[r.id] = ApiRequest.fromJson(r.toJson());
      }
    }
    _touch();
    return nc;
  }

  Future<void> _renumber(String collectionId, String? parentId) async {
    final kids = children(collectionId, parentId);
    for (var i = 0; i < kids.length; i++) {
      final k = kids[i];
      if (k.order == i.toDouble()) continue;
      if (k.folder != null) {
        k.folder!.order = i.toDouble();
        await _folders.put(k.folder!.id, k.folder!.toJson());
      } else {
        k.request!.order = i.toDouble();
        await _requests.put(k.request!.id, k.request!.toJson());
      }
    }
    _touch();
  }

  /// Moves one sibling up/down within its container.
  Future<void> reorder(String collectionId, String? parentId, int from, int to) async {
    final kids = children(collectionId, parentId);
    if (from < 0 || from >= kids.length || to < 0 || to >= kids.length || from == to) return;
    final moved = kids.removeAt(from);
    kids.insert(to, moved);
    for (var i = 0; i < kids.length; i++) {
      final k = kids[i];
      if (k.folder != null) {
        k.folder!.order = i.toDouble();
        await _folders.put(k.folder!.id, k.folder!.toJson());
      } else {
        k.request!.order = i.toDouble();
        await _requests.put(k.request!.id, k.request!.toJson());
      }
    }
    _touch();
  }

  /// Moves a request to another collection/folder (appended at the end).
  Future<void> moveRequest(String id, String collectionId, String? folderId) async {
    final r = _r[id];
    if (r == null) return;
    final oldC = r.collectionId;
    final oldF = r.folderId;
    r
      ..collectionId = collectionId
      ..folderId = folderId
      ..order = _nextOrder(collectionId, folderId) + 1
      ..updatedAt = nowIso();
    await _requests.put(id, r.toJson());
    if (oldC != null) await _renumber(oldC, oldF);
    _touch();
  }

  /// Moves a folder (and its subtree) under another parent of the same collection. Refuses cycles.
  Future<bool> moveFolder(String id, String? newParentId) async {
    final f = _f[id];
    if (f == null) return false;
    if (newParentId == id || (newParentId != null && descendantFolderIds(id).contains(newParentId))) return false;
    final oldParent = f.parentId;
    f
      ..parentId = newParentId
      ..order = _nextOrder(f.collectionId, newParentId) + 1
      ..updatedAt = nowIso();
    await _folders.put(id, f.toJson());
    await _renumber(f.collectionId, oldParent);
    return true;
  }

  Future<void> renameCollection(String id, String name) async {
    final c = await hydratedCollection(id);
    if (c == null || name.trim().isEmpty) return;
    c.name = name.trim();
    await saveCollection(c);
  }

  Future<void> renameFolder(String id, String name) async {
    final f = _f[id];
    if (f == null || name.trim().isEmpty) return;
    f
      ..name = name.trim()
      ..updatedAt = nowIso();
    await _folders.put(id, f.toJson());
    _touch();
  }

  Future<void> setScriptsEnabled(String collectionId, bool enabled) async {
    final c = _c[collectionId];
    if (c == null) return;
    c
      ..scriptsEnabled = enabled
      ..updatedAt = nowIso();
    await _collections.put(c.id, c.toJson());
    _touch();
  }

  Future<void> toggleFavorite(String id) async {
    final r = _r[id];
    if (r == null) return;
    r.favorite = !r.favorite;
    await _requests.put(id, r.toJson());
    _touch();
  }

  Future<void> markUsed(String id) async {
    final list = [id, ...recentIds.value.where((x) => x != id)].take(20).toList();
    await recentIds.save(list);
    _touch();
  }

  // ───────────────────────────────────────────────────────── drafts

  /// Encrypted draft autosave (spec §9.3). The draft id equals the request id for saved requests, or a
  /// fresh id for a new request.
  Future<void> saveDraft(String draftId, ApiRequest draft) async {
    final params = await secrets.persistDraftAuth(draftId, draft.auth);
    await _drafts.put(draftId, {
      'id': draftId,
      'schema': apiRecordSchema,
      'requestId': _r.containsKey(draft.id) ? draft.id : null,
      'request': draft.toJson(),
      'draftSecretParams': params,
      'createdAt': draft.createdAt,
      'updatedAt': nowIso(),
    });
  }

  Future<ApiRequest?> loadDraft(String draftId) async {
    final raw = _drafts.get(draftId);
    if (raw is! Map) return null;
    try {
      final m = jsonMap(raw);
      final r = ApiRequest.fromJson(m['request']);
      await secrets.hydrateDraftAuth(draftId, r.auth, [for (final p in jsonList(m['draftSecretParams'])) str(p)]);
      return r;
    } catch (e) {
      Logger.logs('Corrupt API draft $draftId skipped: $e');
      return null;
    }
  }

  bool hasDraft(String draftId) => _drafts.containsKey(draftId);

  /// Unsaved new-request drafts (not attached to a saved request), newest first.
  List<(String id, String name, String updatedAt)> get newRequestDrafts {
    final out = <(String, String, String)>[];
    for (final k in _drafts.keys) {
      final m = jsonMap(_drafts.get(k));
      if (m['requestId'] != null) continue;
      out.add((k.toString(), str(jsonMap(m['request'])['name'], 'New request'), str(m['updatedAt'])));
    }
    out.sort((a, b) => b.$3.compareTo(a.$3));
    return out;
  }

  Future<void> discardDraft(String draftId) async {
    final m = jsonMap(_drafts.get(draftId));
    await secrets.deleteDraftAuth(draftId, [for (final p in jsonList(m['draftSecretParams'])) str(p)]);
    await _drafts.delete(draftId);
  }

  // ───────────────────────────────────────────────────────── import

  /// Builds the plan with conflicts detected by retained source id and content hash (never by name alone).
  List<ImportPlanItem> planImport(ImportBundle bundle) {
    final out = <ImportPlanItem>[];
    for (final s in bundle.items.where((s) => s.kind != SourceKind.skipped)) {
      final ic = s.collection;
      if (ic != null) {
        final match = _c.values.where((c) => (ic.collection.sourceId != null && c.sourceId == ic.collection.sourceId) || (ic.collection.contentHash != null && c.contentHash == ic.collection.contentHash)).firstOrNull;
        out.add(ImportPlanItem(s, conflictId: match?.id, conflictReason: match == null ? null : (match.contentHash == ic.collection.contentHash ? 'Identical to "${match.name}"' : 'Same source collection as "${match.name}"')));
        continue;
      }
      final ie = s.environment!;
      if (ie.environment.isGlobals) {
        final existing = globals.variables.map((v) => v.key).toSet();
        final clash = ie.environment.variables.where((v) => existing.contains(v.key)).length;
        out.add(ImportPlanItem(s, conflictReason: clash == 0 ? null : '$clash global${clash == 1 ? '' : 's'} already exist'));
        continue;
      }
      final match = _e.values.where((e) => (ie.environment.sourceId != null && e.sourceId == ie.environment.sourceId) || (ie.environment.contentHash != null && e.contentHash == ie.environment.contentHash)).firstOrNull;
      out.add(ImportPlanItem(s, conflictId: match?.id, conflictReason: match == null ? null : 'Matches environment "${match.name}"'));
    }
    return out;
  }

  String _uniqueName(String name, Iterable<String> existing) {
    final names = existing.map((n) => n.toLowerCase()).toSet();
    if (!names.contains(name.toLowerCase())) return name;
    var i = 2;
    while (names.contains('$name ($i)'.toLowerCase())) {
      i++;
    }
    return '$name ($i)';
  }

  /// Commits the selected plan items through a journal: new records are written first, replaced records
  /// are deleted afterwards. Cancel (or a crash) before the commit point removes every added record, so the
  /// active data is unchanged (spec §4.2, §9.4).
  Future<ImportResult> commitImport(List<ImportPlanItem> plan, {GlobalsChoice globalsChoice = GlobalsChoice.mergeKeepExisting, ImportCancel? cancel, void Function(double)? onProgress}) async {
    await ensureLoaded();
    final result = ImportResult();
    final added = <String, List<String>>{Boxes.apiCollections: [], Boxes.apiFolders: [], Boxes.apiRequests: [], Boxes.apiEnvironments: []};
    final addedSecrets = <String>[];
    final toDeleteCollections = <String>[];
    final toDeleteEnvs = <String>[];
    final prefs = HiveService.to.openedBox(Boxes.toolPreferences);
    Future<void> journal(String phase) => prefs.put(_journalKey, {'phase': phase, 'added': added, 'secrets': addedSecrets, 'deleteCollections': toDeleteCollections, 'deleteEnvironments': toDeleteEnvs});

    final selected = plan.where((p) => p.selected && p.choice != ConflictChoice.skip).toList();
    result.skipped = plan.length - selected.length;
    final total = selected.fold<int>(0, (n, p) => n + 1 + (p.source.collection?.requests.length ?? 0) + (p.source.collection?.folders.length ?? 0));
    var done = 0;
    void tick([int n = 1]) {
      done += n;
      if (total > 0) onProgress?.call(done / total);
    }

    Map<String, dynamic>? globalsBackup;
    try {
      await journal('adding');
      final names = _c.values.map((c) => c.name).toList();
      for (final p in selected) {
        cancel?.check();
        final ic = p.source.collection;
        if (ic != null) {
          final c = ic.collection;
          if (p.choice == ConflictChoice.replace && p.conflictId != null) {
            toDeleteCollections.add(p.conflictId!);
            result.replaced++;
          } else {
            c.name = _uniqueName(c.name, names);
          }
          names.add(c.name);
          await _persistSecretsTracked(c.auth, addedSecrets);
          await secrets.persistVariables(c.variables);
          addedSecrets.addAll(c.variables.map((v) => v.secretRef).whereType<String>());
          added[Boxes.apiCollections]!.add(c.id);
          await journal('adding');
          await _collections.put(c.id, c.toJson());
          final folderBatch = <String, dynamic>{};
          for (final f in ic.folders) {
            await _persistSecretsTracked(f.auth, addedSecrets);
            folderBatch[f.id] = f.toJson();
          }
          added[Boxes.apiFolders]!.addAll(folderBatch.keys);
          await journal('adding');
          await _folders.putAll(folderBatch);
          tick(1 + ic.folders.length);
          const chunk = 250;
          for (var i = 0; i < ic.requests.length; i += chunk) {
            cancel?.check();
            final batch = <String, dynamic>{};
            for (final r in ic.requests.skip(i).take(chunk)) {
              await _persistSecretsTracked(r.auth, addedSecrets);
              batch[r.id] = r.toJson();
            }
            added[Boxes.apiRequests]!.addAll(batch.keys);
            await journal('adding');
            await _requests.putAll(batch);
            tick(batch.length);
            await Future<void>.delayed(Duration.zero); // keep the UI responsive
          }
          result.collections++;
          result.folders += ic.folders.length;
          result.requests += ic.requests.length;
          continue;
        }
        final env = p.source.environment!.environment;
        if (env.isGlobals) {
          if (globalsChoice == GlobalsChoice.skip) {
            result.skipped++;
            tick();
            continue;
          }
          globalsBackup ??= globals.toJson();
          final g = globals;
          for (final v in env.variables) {
            final idx = g.variables.indexWhere((x) => x.key == v.key);
            if (idx < 0) {
              g.variables.add(v);
            } else if (globalsChoice == GlobalsChoice.replaceConflicting) {
              g.variables[idx] = v..id = g.variables[idx].id;
            }
          }
          await secrets.persistVariables(g.variables);
          addedSecrets.addAll(env.variables.map((v) => v.secretRef).whereType<String>());
          await journal('adding');
          await _globals.put(g.id, g.toJson());
          result.globals++;
          tick();
          continue;
        }
        if (p.choice == ConflictChoice.replace && p.conflictId != null) {
          toDeleteEnvs.add(p.conflictId!);
          result.replaced++;
        } else {
          env.name = _uniqueName(env.name, _e.values.map((e) => e.name));
        }
        await secrets.persistVariables(env.variables);
        addedSecrets.addAll(env.variables.map((v) => v.secretRef).whereType<String>());
        added[Boxes.apiEnvironments]!.add(env.id);
        await journal('adding');
        await _envs.put(env.id, env.toJson());
        result.environments++;
        tick();
      }
      cancel?.check();
      // Commit point: from here on the import is applied; replaced records are removed.
      await journal('deleting');
      for (final id in toDeleteCollections) {
        await deleteCollection(id);
      }
      for (final id in toDeleteEnvs) {
        final wasActive = activeEnvironmentId.value == id;
        await deleteEnvironment(id);
        final replacement = plan.firstWhereOrNull((p) => p.conflictId == id)?.source.environment?.environment.id;
        if (wasActive && replacement != null) await activeEnvironmentId.save(replacement);
      }
      await prefs.delete(_journalKey);
    } catch (e) {
      await _rollback(added, addedSecrets);
      if (globalsBackup != null) {
        await _globals.put(globalsBackup['id'], globalsBackup);
      }
      await prefs.delete(_journalKey);
      await reload();
      rethrow;
    }
    await reload();
    return result;
  }

  Future<void> _persistSecretsTracked(ApiAuth? a, List<String> sink) async {
    await secrets.persistAuth(a);
    if (a != null) sink.addAll(a.secretRefs.values);
  }

  Future<void> _rollback(Map<String, List<String>> added, List<String> secretRefs) async {
    final boxes = {Boxes.apiCollections: _collections, Boxes.apiFolders: _folders, Boxes.apiRequests: _requests, Boxes.apiEnvironments: _envs};
    for (final e in added.entries) {
      final b = boxes[e.key];
      if (b != null && e.value.isNotEmpty) await b.deleteAll(e.value);
    }
    for (final r in secretRefs) {
      try {
        await secrets.store.delete(r);
      } catch (_) {}
    }
  }

  /// Interrupted-import recovery: an import that crashed before its commit point is rolled back; one that
  /// crashed while deleting replaced records finishes the deletes.
  Future<void> _recoverJournal() async {
    final prefs = HiveService.to.openedBox(Boxes.toolPreferences);
    final j = prefs.get(_journalKey);
    if (j is! Map) return;
    final m = jsonMap(j);
    try {
      if (m['phase'] == 'adding') {
        await _rollback({for (final e in jsonMap(m['added']).entries) e.key: [for (final x in jsonList(e.value)) str(x)]}, [for (final x in jsonList(m['secrets'])) str(x)]);
        Logger.logs('Rolled back an interrupted API import');
      } else if (m['phase'] == 'deleting') {
        final cols = [for (final x in jsonList(m['deleteCollections'])) str(x)];
        final envs = [for (final x in jsonList(m['deleteEnvironments'])) str(x)];
        for (final id in cols) {
          await _folders.deleteAll(_folders.keys.where((k) => jsonMap(_folders.get(k))['collectionId'] == id).toList());
          await _requests.deleteAll(_requests.keys.where((k) => jsonMap(_requests.get(k))['collectionId'] == id).toList());
          await _collections.delete(id);
        }
        await _envs.deleteAll(envs);
      }
    } finally {
      await prefs.delete(_journalKey);
    }
  }
}
