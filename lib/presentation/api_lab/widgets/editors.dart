import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../data/repositories/api_lab/api_workspace.dart';
import '../../../data/providers/api_lab/oauth2.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/variables.dart';
import '../../../data/services/api_lab/api_lab_service.dart';
import 'api_widgets.dart';

/// Auth editor for a request, folder or collection (spec §9.6). `null` auth = inherit (requests/folders).
class AuthEditor extends StatelessWidget {
  const AuthEditor({
    super.key,
    required this.auth,
    required this.onChanged,
    required this.ownerId,
    this.allowInherit = true,
    this.inheritedFrom,
    this.chain,
    this.lookup,
  });

  final ApiAuth? auth;
  final ValueChanged<ApiAuth?> onChanged;

  /// Request/folder/collection id that owns OAuth tokens configured here.
  final String ownerId;
  final bool allowInherit;

  /// Effective auth source when this level inherits ("Collection Shop API", "None").
  final String? inheritedFrom;
  final RequestChain? chain;
  final VarStatus? Function(String)? lookup;

  String get _type => auth?.type ?? (allowInherit ? AuthTypes.inherit : AuthTypes.noauth);

  void _setType(AuthEditorController ctrl, String t) {
    ctrl.clearFields();
    if (t == AuthTypes.inherit) {
      onChanged(null);
    } else {
      onChanged(ApiAuth(type: t, values: t == AuthTypes.oauth2 ? {'grant_type': 'client_credentials', 'addTokenTo': 'header'} : (t == AuthTypes.apikey ? {'in': 'header'} : {})));
    }
    ctrl.update();
  }

  Widget _field(BuildContext context, AuthEditorController ctrl, String param, String label, {bool secret = false, String? hint}) {
    final a = auth!;
    final c = ctrl.fieldFor(param, a.v(param), lookup);
    final hidden = secret && !ctrl.revealed.contains(param) && !isPureReference(c.text);
    final missing = a.missingSecrets.contains(param) && c.text.isEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        key: ValueKey('api-auth-$param'),
        controller: c,
        obscureText: hidden,
        style: AppTheme.mono(context),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          errorText: missing ? 'Secret value missing: enter it again' : null,
          suffixIcon: secret
              ? IconButton(
                  tooltip: hidden ? 'Reveal value' : 'Hide value',
                  icon: Icon(hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                  onPressed: () => ctrl.setRevealed(param, hidden),
                )
              : null,
        ),
        onChanged: (v) {
          a.values[param] = v;
          if (v.isNotEmpty) a.missingSecrets.remove(param);
          onChanged(a);
        },
      ),
    );
  }

  Widget _choice(AuthEditorController ctrl, String param, List<(String, String)> options, String fallback) {
    final a = auth!;
    final current = a.v(param, fallback);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DfChoiceChips<String>(
        values: [for (final o in options) o.$1],
        selected: current,
        label: (v) => options.firstWhere((o) => o.$1 == v, orElse: () => (v, v)).$2,
        onSelected: (v) {
          a.values[param] = v;
          onChanged(a);
          ctrl.update();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<AuthEditorController>(
      create: () => AuthEditorController(ownerId),
      didUpdate: (c) => c.sync(ownerId),
      builder: (c) => _body(context, c),
    );
  }

  Widget _body(BuildContext context, AuthEditorController ctrl) {
    final type = _type;
    final options = [
      if (allowInherit) AuthTypes.inherit,
      AuthTypes.noauth,
      AuthTypes.basic,
      AuthTypes.bearer,
      AuthTypes.apikey,
      AuthTypes.oauth2,
      if (!AuthTypes.editable.contains(type)) type,
    ];
    final a = auth;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const ValueKey('api-auth-type'),
          initialValue: type,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Auth type'),
          items: [for (final t in options) DropdownMenuItem(value: t, child: Text(AuthTypes.label(t), overflow: TextOverflow.ellipsis))],
          onChanged: (t) {
            if (t != null && t != type) _setType(ctrl, t);
          },
        ),
        const SizedBox(height: 12),
        ...switch (type) {
          AuthTypes.inherit => [DfBanner('Inherits auth from the parent. Effective: ${inheritedFrom ?? 'None'}.', tone: DfTone.info)],
          AuthTypes.noauth => [const DfBanner('No auth. This also stops inheritance from folders and the collection.', tone: DfTone.info)],
          AuthTypes.basic => [_field(context, ctrl, 'username', 'Username'), _field(context, ctrl, 'password', 'Password', secret: true)],
          AuthTypes.bearer => [_field(context, ctrl, 'token', 'Token', secret: true)],
          AuthTypes.apikey => [
              _field(context, ctrl, 'key', 'Key name', hint: 'X-API-Key'),
              _field(context, ctrl, 'value', 'Value', secret: true),
              _choice(ctrl, 'in', const [('header', 'Header'), ('query', 'Query param')], 'header'),
            ],
          AuthTypes.oauth2 => _oauth(context, ctrl, a!),
          _ => [
              DfBanner(
                '${AuthTypes.label(type)} is preserved for export but cannot be executed in this version. Choose a supported auth type, add an Authorization header manually, or send without auth.',
                tone: DfTone.warning,
                title: 'Unsupported auth',
              ),
            ],
        },
        if (a != null && AuthTypes.supported.contains(type) && type != AuthTypes.noauth)
          Text('Secrets are stored in the system keystore, never in the workspace database. Use {{variables}} to share values.', style: context.tt.bodySmall),
      ],
    );
  }

  List<Widget> _oauth(BuildContext context, AuthEditorController ctrl, ApiAuth a) {
    final grant = a.v('grant_type', 'authorization_code');
    final code = grant != 'client_credentials';
    final t = ctrl.token;
    return [
      _choice(ctrl, 'grant_type', const [('client_credentials', 'Client credentials'), ('authorization_code_with_pkce', 'Auth code + PKCE'), ('authorization_code', 'Auth code')], 'authorization_code'),
      if (!const {'client_credentials', 'authorization_code', 'authorization_code_with_pkce'}.contains(grant))
        DfBanner('Grant type "$grant" is not supported (preserved for export).', tone: DfTone.warning),
      if (code) _field(context, ctrl, 'authUrl', 'Authorization URL', hint: 'https://provider.example/authorize'),
      _field(context, ctrl, 'accessTokenUrl', 'Access token URL', hint: 'https://provider.example/token'),
      _field(context, ctrl, 'clientId', 'Client ID'),
      _field(context, ctrl, 'clientSecret', 'Client secret (optional for PKCE)', secret: true),
      _field(context, ctrl, 'scope', 'Scope'),
      _choice(ctrl, 'client_authentication', const [('header', 'Credentials as Basic header'), ('body', 'Credentials in body')], 'header'),
      _choice(ctrl, 'addTokenTo', const [('header', 'Token in header'), ('queryParams', 'Token in query')], 'header'),
      _field(context, ctrl, 'headerPrefix', 'Header prefix', hint: 'Bearer'),
      if (code)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text('The authorization page opens in the system browser and returns to a temporary loopback address on this phone (http://127.0.0.1:<port>/callback). Register that redirect with your provider.', style: context.tt.bodySmall),
        ),
      DfCard(
        color: context.df.surfaceMuted,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              !ctrl.tokenLoaded
                  ? 'Checking stored token…'
                  : t == null
                      ? 'No access token stored.'
                      : 'Access token stored (${secretHint(t.accessToken)})${t.expiresAt == null ? '' : ' · ${t.isExpired() ? 'expired' : 'expires'} ${Format.dateTime(t.expiresAt!)}'}${t.refreshToken != null ? ' · refresh token available' : ''}',
              style: context.tt.bodyMedium,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: ctrl.fetching ? null : () => ctrl.fetchToken(auth, chain),
                  icon: ctrl.fetching ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.key_rounded),
                  label: Text(ctrl.fetching ? 'Waiting for provider…' : 'Get new access token'),
                ),
                if (t != null)
                  TextButton(
                    onPressed: ctrl.deleteToken,
                    child: const Text('Delete token'),
                  ),
              ],
            ),
          ],
        ),
      ),
    ];
  }
}

/// Local state of one [AuthEditor]: field controllers, revealed secrets and the stored OAuth token of [ownerId].
class AuthEditorController extends GetxController {
  AuthEditorController(this.ownerId);

  /// Request/folder/collection whose OAuth token is shown.
  String ownerId;
  final Map<String, VarHighlightController> _fields = {};
  final Set<String> revealed = {};
  OAuthToken? token;
  bool tokenLoaded = false;
  bool fetching = false;

  @override
  void onInit() {
    super.onInit();
    _loadToken();
  }

  /// Reloads the token when the parent switches to another owner.
  void sync(String owner) {
    if (owner == ownerId) return;
    ownerId = owner;
    _loadToken();
  }

  Future<void> _loadToken() async {
    try {
      final t = await ApiWorkspace.to.tokens.read(ownerId);
      if (isClosed) return;
      token = t;
      tokenLoaded = true;
      update();
    } catch (_) {
      if (isClosed) return;
      tokenLoaded = true;
      update();
    }
  }

  /// Text controller of [param], created with [initial] on first use.
  VarHighlightController fieldFor(String param, String initial, VarStatus? Function(String)? lookup) {
    final c = _fields.putIfAbsent(param, () => VarHighlightController(text: initial, lookup: lookup));
    c.lookup = lookup;
    return c;
  }

  /// Drops every field controller (the auth type changed, so the fields are different).
  void clearFields() {
    for (final c in _fields.values) {
      c.dispose();
    }
    _fields.clear();
  }

  /// Reveals [param] when it is [hidden], hides it otherwise.
  void setRevealed(String param, bool hidden) {
    hidden ? revealed.add(param) : revealed.remove(param);
    update();
  }

  Future<void> fetchToken(ApiAuth? auth, RequestChain? chain) async {
    final a = auth;
    if (a == null) return;
    fetching = true;
    update();
    try {
      final t = await ApiLabService.to.fetchOAuthToken(a, ownerId, chain ?? const RequestChain());
      if (!isClosed) {
        token = t;
        update();
      }
      DfFeedback.toast('Access token stored securely');
    } on OAuthException catch (e) {
      DfFeedback.toast(e.message, error: true);
    } catch (e) {
      Logger.logs('OAuth token request failed: ${e.runtimeType}');
      DfFeedback.toast('The token request failed: $e', error: true);
    } finally {
      if (!isClosed) {
        fetching = false;
        update();
      }
    }
  }

  Future<void> deleteToken() async {
    await ApiWorkspace.to.tokens.delete(ownerId);
    if (isClosed) return;
    token = null;
    update();
  }

  @override
  void onClose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.onClose();
  }
}

/// Variable rows of an environment, globals or a collection (spec §4.2 VariableEntry): enabled flag, key,
/// value, secret flag with masked display and explicit reveal; missing secrets prompt for a value.
class VariablesEditor extends StatelessWidget {
  const VariablesEditor({super.key, required this.variables, required this.onChanged, this.idPrefix = 'var'});
  final List<VariableEntry> variables;
  final VoidCallback onChanged;
  final String idPrefix;

  void _changed(VariablesEditorController c) {
    c.update();
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<VariablesEditorController>(
      create: VariablesEditorController.new,
      didUpdate: (c) => c.prune(variables),
      builder: (c) => _body(context, c),
    );
  }

  Widget _body(BuildContext context, VariablesEditorController c) {
    final vars = variables;
    final dups = duplicateKeys(vars);
    final missing = vars.where((v) => v.secret && v.secretMissing && v.value.isEmpty).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (missing > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: DfBanner('$missing secret value${missing == 1 ? ' is' : 's are'} missing (not included in the import or backup). Enter the values below; requests that use them are blocked until then.', tone: DfTone.warning, title: 'Missing secrets'),
          ),
        if (dups.isNotEmpty)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: DfBanner('Duplicate keys: ${dups.join(', ')}. The last enabled entry wins.', tone: DfTone.warning)),
        if (vars.isEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('No variables yet.', style: context.tt.bodySmall)),
        for (var i = 0; i < vars.length; i++) _row(context, c, i, vars[i]),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: ValueKey('$idPrefix-add'),
            onPressed: () {
              vars.add(VariableEntry());
              _changed(c);
            },
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add variable'),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, VariablesEditorController c, int i, VariableEntry v) {
    final (k, val) = c.fieldsFor(v);
    final hidden = v.secret && !c.revealed.contains(v.id);
    final missing = v.secret && v.secretMissing && v.value.isEmpty;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
      decoration: BoxDecoration(border: Border.all(color: missing ? context.df.error : context.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Checkbox(
                value: v.enabled,
                semanticLabel: v.enabled ? 'Variable enabled' : 'Variable disabled',
                onChanged: (x) {
                  v.enabled = x ?? true;
                  _changed(c);
                },
              ),
              Expanded(
                child: TextField(
                  key: ValueKey('$idPrefix-key-$i'),
                  controller: k,
                  style: AppTheme.mono(context),
                  decoration: const InputDecoration(labelText: 'Key', isDense: true),
                  onChanged: (s) {
                    v.key = s;
                    onChanged();
                  },
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Variable actions',
                onSelected: (a) {
                  switch (a) {
                    case 'dup':
                      variables.insert(i + 1, v.copy()
                        ..id = VariableEntry().id
                        ..secretRef = null);
                    case 'del':
                      variables.removeAt(i);
                  }
                  _changed(c);
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'dup', child: Text('Duplicate')),
                  PopupMenuItem(value: 'del', child: Text('Delete')),
                ],
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: TextField(
              key: ValueKey('$idPrefix-value-$i'),
              controller: val,
              obscureText: hidden,
              style: AppTheme.mono(context),
              decoration: InputDecoration(
                labelText: v.secret ? 'Secret value' : 'Value',
                isDense: true,
                errorText: missing ? 'Secret value missing: enter it' : null,
                suffixIcon: v.secret
                    ? IconButton(
                        key: ValueKey('$idPrefix-reveal-$i'),
                        tooltip: hidden ? 'Reveal value' : 'Hide value',
                        icon: Icon(hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                        onPressed: () => c.setRevealed(v.id, hidden),
                      )
                    : null,
              ),
              onChanged: (s) {
                v.value = s;
                if (s.isNotEmpty) v.secretMissing = false;
                onChanged();
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Row(
              children: [
                Checkbox(
                  key: ValueKey('$idPrefix-secret-$i'),
                  value: v.secret,
                  semanticLabel: 'Secret',
                  onChanged: (x) {
                    v.secret = x ?? false;
                    _changed(c);
                  },
                ),
                Flexible(child: Text('Secret (stored in the system keystore, masked)', style: context.tt.bodySmall)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Local state of one [VariablesEditor]: key/value text controllers per variable id and revealed secrets.
class VariablesEditorController extends GetxController {
  final Map<String, (TextEditingController, TextEditingController)> _fields = {};
  final Set<String> revealed = {};

  /// Key and value controllers of [v], created on first use.
  (TextEditingController, TextEditingController) fieldsFor(VariableEntry v) =>
      _fields.putIfAbsent(v.id, () => (TextEditingController(text: v.key), TextEditingController(text: v.value)));

  /// Disposes the controllers of variables the parent no longer passes.
  void prune(List<VariableEntry> variables) {
    final ids = variables.map((v) => v.id).toSet();
    for (final id in _fields.keys.where((k) => !ids.contains(k)).toList()) {
      final c = _fields.remove(id)!;
      c.$1.dispose();
      c.$2.dispose();
    }
  }

  /// Reveals [id] when it is [hidden], hides it otherwise.
  void setRevealed(String id, bool hidden) {
    hidden ? revealed.add(id) : revealed.remove(id);
    update();
  }

  @override
  void onClose() {
    for (final c in _fields.values) {
      c.$1.dispose();
      c.$2.dispose();
    }
    super.onClose();
  }
}
