import 'dart:convert';

import 'package:hive_ce/hive.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/service/getx_service/secure_store.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/postman_cloud.dart';
import 'api_secrets.dart';

/// One Postman account known to this phone. The record holds no credential: the API key or sign-in tokens
/// live in secure storage under [credentialRef] (`devfriend.secret.api.<uuid>`), and only while connected.
class PostmanAccount {
  PostmanAccount({
    String? id,
    required this.userId,
    this.username = '',
    this.fullName = '',
    this.email = '',
    this.teamName = '',
    this.method = ConnectionMethod.apiKey,
    this.region = PostmanRegion.us,
    this.credentialRef,
    List<String>? selectedWorkspaces,
    Map<String, String>? workspaceNames,
    this.lastSyncAt,
    this.lastAttemptAt,
    this.lastSummary,
    String? createdAt,
    String? updatedAt,
  })  : id = id ?? Ids.uuid(),
        selectedWorkspaces = selectedWorkspaces ?? [],
        workspaceNames = workspaceNames ?? {},
        createdAt = createdAt ?? nowIso(),
        updatedAt = updatedAt ?? nowIso();

  static const schemaVersion = 1;

  String id;

  /// Postman user id (from `GET /me` or `getAuthenticatedUser`).
  String userId;
  String username;
  String fullName;
  String email;
  String teamName;
  ConnectionMethod method;
  PostmanRegion region;
  String? credentialRef;

  /// Workspaces chosen for this account (remembered across sign-ins).
  List<String> selectedWorkspaces;
  Map<String, String> workspaceNames;

  /// Last sync that finished without failures.
  String? lastSyncAt;
  String? lastAttemptAt;
  Map<String, dynamic>? lastSummary;
  String createdAt;
  String updatedAt;

  bool get connected => credentialRef != null;
  String get display => fullName.isNotEmpty ? fullName : (username.isNotEmpty ? username : 'Postman user $userId');
  String workspaceName(String id) => workspaceNames[id] ?? 'Workspace';

  void applyUser(RemoteUser u) {
    username = u.username;
    fullName = u.fullName;
    email = u.email;
    teamName = u.teamName;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'schema': schemaVersion,
        'kind': 'account',
        'userId': userId,
        'username': username,
        'fullName': fullName,
        'email': email,
        'teamName': teamName,
        'method': method.name,
        'region': region.name,
        'credentialRef': ?credentialRef,
        'selectedWorkspaces': selectedWorkspaces,
        'workspaceNames': workspaceNames,
        'lastSyncAt': ?lastSyncAt,
        'lastAttemptAt': ?lastAttemptAt,
        'lastSummary': ?lastSummary,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  static PostmanAccount fromJson(Map<String, dynamic> m) => PostmanAccount(
        id: strOrNull(m['id']),
        userId: str(m['userId']),
        username: str(m['username']),
        fullName: str(m['fullName']),
        email: str(m['email']),
        teamName: str(m['teamName']),
        method: m['method'] == ConnectionMethod.browser.name ? ConnectionMethod.browser : ConnectionMethod.apiKey,
        region: regionFrom(strOrNull(m['region'])),
        credentialRef: strOrNull(m['credentialRef']),
        selectedWorkspaces: [for (final x in jsonList(m['selectedWorkspaces'])) str(x)],
        workspaceNames: jsonMap(m['workspaceNames']).map((k, v) => MapEntry(k, str(v))),
        lastSyncAt: strOrNull(m['lastSyncAt']),
        lastAttemptAt: strOrNull(m['lastAttemptAt']),
        lastSummary: m['lastSummary'] is Map ? jsonMap(m['lastSummary']) : null,
        createdAt: strOrNull(m['createdAt']),
        updatedAt: strOrNull(m['updatedAt']),
      );
}

/// Account records in the encrypted `api_postman` box, credentials in secure storage.
class PostmanStore {
  PostmanStore({SecureStore? secureStore}) : _secureOverride = secureStore;

  final SecureStore? _secureOverride;
  SecureStore get _secure => _secureOverride ?? HiveService.to.secure;

  Future<Box<dynamic>> _box() => HiveService.to.box(Boxes.apiPostman);

  Future<List<PostmanAccount>> accounts() async {
    final b = await _box();
    final out = <PostmanAccount>[];
    for (final k in b.keys) {
      final raw = b.get(k);
      if (raw is! Map) continue;
      final m = jsonMap(raw);
      if (m['kind'] != 'account') continue;
      try {
        out.add(PostmanAccount.fromJson(m));
      } catch (e) {
        Logger.logs('Skipped corrupt Postman account record: $e');
      }
    }
    return out;
  }

  Future<PostmanAccount?> byUser(String userId, PostmanRegion region) async => (await accounts()).where((a) => a.userId == userId && a.region == region).firstOrNull;

  Future<void> save(PostmanAccount a) async {
    a.updatedAt = nowIso();
    await (await _box()).put(a.id, a.toJson());
  }

  Future<void> delete(PostmanAccount a) async {
    await deleteCredential(a);
    await (await _box()).delete(a.id);
  }

  /// Stores the credential JSON (`{type: apiKey, key}` or the sign-in tokens) and links it to [a].
  Future<void> writeCredential(PostmanAccount a, Map<String, dynamic> credential) async {
    final ref = a.credentialRef ?? ApiSecrets.newRef();
    await _secure.write(ref, jsonEncode(credential));
    a.credentialRef = ref;
  }

  Future<Map<String, dynamic>?> readCredential(PostmanAccount a) async {
    final ref = a.credentialRef;
    if (ref == null) return null;
    try {
      final raw = await _secure.read(ref);
      if (raw == null) return null;
      final d = jsonDecode(raw);
      return d is Map ? jsonMap(d) : null;
    } catch (e) {
      Logger.logs('Postman credential could not be read: ${e.runtimeType}');
      return null;
    }
  }

  Future<void> deleteCredential(PostmanAccount a) async {
    final ref = a.credentialRef;
    if (ref == null) return;
    try {
      await _secure.delete(ref);
    } catch (e) {
      Logger.logs('Postman credential could not be deleted: ${e.runtimeType}');
    }
    a.credentialRef = null;
  }
}
