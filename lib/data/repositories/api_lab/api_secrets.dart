import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/secure_store.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../domain/api_lab/model.dart';

/// Moves API secret values between in-memory entities and OS secure storage (spec §4.1/§4.3). Hive records
/// keep only `devfriend.secret.api.<uuid>` references and a masked hint. A reference without a stored value
/// (e.g. after restoring a backup, which never contains secrets) is surfaced as "missing secret", never as
/// an empty value.
class ApiSecrets {
  ApiSecrets(this.store);

  final SecureStore store;

  static String newRef() => 'devfriend.secret.api.${Ids.uuid()}';

  static String draftKey(String draftId, String param) => 'devfriend.secret.api.draft-$draftId-$param';

  Future<String?> _read(String key) async {
    try {
      return await store.read(key);
    } catch (e) {
      Logger.logs('Secure storage read failed: ${e.runtimeType}');
      return null;
    }
  }

  /// Writes secret auth parameters; non-secret values (and `{{var}}` references) stay in the record.
  Future<void> persistAuth(ApiAuth? a) async {
    if (a == null) return;
    for (final k in a.values.keys.toList()) {
      if (!AuthTypes.isSecretParam(a.type, k)) continue;
      final v = a.values[k]!;
      if (v.isEmpty || isPureReference(v)) {
        final old = a.secretRefs.remove(k);
        a.secretHints.remove(k);
        a.missingSecrets.remove(k);
        if (old != null) await store.delete(old);
        continue;
      }
      final ref = a.secretRefs[k] ?? newRef();
      await store.write(ref, v);
      a.secretRefs[k] = ref;
      a.secretHints[k] = secretHint(v);
      a.missingSecrets.remove(k);
    }
  }

  Future<void> hydrateAuth(ApiAuth? a) async {
    if (a == null) return;
    for (final e in a.secretRefs.entries) {
      if (a.values[e.key]?.isNotEmpty ?? false) continue;
      final v = await _read(e.value);
      if (v == null) {
        a.missingSecrets.add(e.key);
      } else {
        a.values[e.key] = v;
        a.missingSecrets.remove(e.key);
      }
    }
  }

  Future<void> deleteAuth(ApiAuth? a) async {
    if (a == null) return;
    for (final r in a.secretRefs.values) {
      await store.delete(r);
    }
  }

  Future<void> persistVariables(List<VariableEntry> vars) async {
    await persistLocalValues(vars);
    for (final v in vars) {
      if (v.secret) {
        if (v.secretMissing && v.value.isEmpty) continue; // nothing to store; keep the reference/missing state
        final ref = v.secretRef ?? newRef();
        await store.write(ref, v.value);
        v.secretRef = ref;
        v.secretHint = secretHint(v.value);
        v.secretMissing = false;
      } else if (v.secretRef != null) {
        await store.delete(v.secretRef!);
        v.secretRef = null;
        v.secretHint = null;
      }
    }
  }

  /// Device-local values of shared (Postman) variables always live in secure storage, whatever their type:
  /// they may hold credentials that the shared workspace does not.
  Future<void> persistLocalValues(List<VariableEntry> vars) async {
    for (final v in vars) {
      if (v.localValue != null) {
        final ref = v.localRef ?? newRef();
        await store.write(ref, v.localValue!);
        v.localRef = ref;
        v.localHint = secretHint(v.localValue!);
        v.localCleared = false;
      } else if (v.localCleared) {
        if (v.localRef != null) await store.delete(v.localRef!);
        v.localRef = null;
        v.localHint = null;
        v.localCleared = false;
      }
    }
  }

  Future<void> hydrateVariables(List<VariableEntry> vars) async {
    for (final v in vars.where((v) => v.localRef != null && v.localValue == null)) {
      v.localValue = await _read(v.localRef!);
    }
    for (final v in vars.where((v) => v.secret && v.secretRef != null)) {
      final value = await _read(v.secretRef!);
      if (value == null) {
        v.secretMissing = true;
        v.value = '';
      } else {
        v.secretMissing = false;
        v.value = value;
      }
    }
  }

  Future<void> deleteVariables(List<VariableEntry> vars) async {
    for (final v in vars) {
      if (v.secretRef != null) await store.delete(v.secretRef!);
      if (v.localRef != null) await store.delete(v.localRef!);
    }
  }

  /// Draft secrets live under draft-owned keys so editing a draft never overwrites the saved request's
  /// secret until the user saves.
  Future<List<String>> persistDraftAuth(String draftId, ApiAuth? a) async {
    final keys = <String>[];
    if (a == null) return keys;
    for (final e in a.values.entries) {
      if (!AuthTypes.isSecretParam(a.type, e.key) || e.value.isEmpty || isPureReference(e.value)) continue;
      final key = draftKey(draftId, e.key);
      await store.write(key, e.value);
      keys.add(e.key);
    }
    return keys;
  }

  Future<void> hydrateDraftAuth(String draftId, ApiAuth? a, List<String> params) async {
    if (a == null) return;
    for (final p in params) {
      final v = await _read(draftKey(draftId, p));
      if (v != null) {
        a.values[p] = v;
        a.missingSecrets.remove(p);
      }
    }
    await hydrateAuth(a);
  }

  Future<void> deleteDraftAuth(String draftId, List<String> params) async {
    for (final p in params) {
      await store.delete(draftKey(draftId, p));
    }
  }
}
