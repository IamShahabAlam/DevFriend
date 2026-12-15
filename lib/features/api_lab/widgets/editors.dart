import 'package:flutter/material.dart';

import '../../../core/services/logger.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/utils/format.dart';
import '../../../core/widgets/df_components.dart';
import '../../../core/widgets/df_io.dart';
import '../data/api_workspace.dart';
import '../engine/oauth2.dart';
import '../logic/model.dart';
import '../logic/variables.dart';
import '../service/api_lab_service.dart';
import 'api_widgets.dart';

/// Auth editor for a request, folder or collection (spec §9.6). `null` auth = inherit (requests/folders).
class AuthEditor extends StatefulWidget {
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

  @override
  State<AuthEditor> createState() => _AuthEditorState();
}

class _AuthEditorState extends State<AuthEditor> {
  final Map<String, VarHighlightController> _c = {};
  final Set<String> _revealed = {};
  OAuthToken? _token;
  bool _tokenLoaded = false;
  bool _fetching = false;

  @override
  void initState() {
    super.initState();
    _loadToken();
  }

  @override
  void didUpdateWidget(covariant AuthEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ownerId != widget.ownerId) _loadToken();
  }

  Future<void> _loadToken() async {
    try {
      final t = await ApiWorkspace.to.tokens.read(widget.ownerId);
      if (mounted) {
        setState(() {
          _token = t;
          _tokenLoaded = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _tokenLoaded = true);
    }
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  String get _type => widget.auth?.type ?? (widget.allowInherit ? AuthTypes.inherit : AuthTypes.noauth);

  void _setType(String t) {
    for (final c in _c.values) {
      c.dispose();
    }
    _c.clear();
    if (t == AuthTypes.inherit) {
      widget.onChanged(null);
    } else {
      widget.onChanged(ApiAuth(type: t, values: t == AuthTypes.oauth2 ? {'grant_type': 'client_credentials', 'addTokenTo': 'header'} : (t == AuthTypes.apikey ? {'in': 'header'} : {})));
    }
  }

  Widget _field(String param, String label, {bool secret = false, String? hint}) {
    final a = widget.auth!;
    final c = _c.putIfAbsent(param, () => VarHighlightController(text: a.v(param), lookup: widget.lookup));
    c.lookup = widget.lookup;
    final hidden = secret && !_revealed.contains(param) && !isPureReference(c.text);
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
                  onPressed: () => setState(() => hidden ? _revealed.add(param) : _revealed.remove(param)),
                )
              : null,
        ),
        onChanged: (v) {
          a.values[param] = v;
          if (v.isNotEmpty) a.missingSecrets.remove(param);
          widget.onChanged(a);
        },
      ),
    );
  }

  Widget _choice(String param, List<(String, String)> options, String fallback) {
    final a = widget.auth!;
    final current = a.v(param, fallback);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DfChoiceChips<String>(
        values: [for (final o in options) o.$1],
        selected: current,
        label: (v) => options.firstWhere((o) => o.$1 == v, orElse: () => (v, v)).$2,
        onSelected: (v) {
          a.values[param] = v;
          widget.onChanged(a);
          setState(() {});
        },
      ),
    );
  }

  Future<void> _fetchToken() async {
    final a = widget.auth;
    if (a == null) return;
    setState(() => _fetching = true);
    try {
      final chain = widget.chain ?? const RequestChain();
      final t = await ApiLabService.to.fetchOAuthToken(a, widget.ownerId, chain);
      if (mounted) setState(() => _token = t);
      DfFeedback.toast('Access token stored securely');
    } on OAuthException catch (e) {
      DfFeedback.toast(e.message, error: true);
    } catch (e) {
      Logger.logs('OAuth token request failed: ${e.runtimeType}');
      DfFeedback.toast('The token request failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = _type;
    final options = [
      if (widget.allowInherit) AuthTypes.inherit,
      AuthTypes.noauth,
      AuthTypes.basic,
      AuthTypes.bearer,
      AuthTypes.apikey,
      AuthTypes.oauth2,
      if (!AuthTypes.editable.contains(type)) type,
    ];
    final a = widget.auth;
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
            if (t != null && t != type) setState(() => _setType(t));
          },
        ),
        const SizedBox(height: 12),
        ...switch (type) {
          AuthTypes.inherit => [DfBanner('Inherits auth from the parent. Effective: ${widget.inheritedFrom ?? 'None'}.', tone: DfTone.info)],
          AuthTypes.noauth => [const DfBanner('No auth. This also stops inheritance from folders and the collection.', tone: DfTone.info)],
          AuthTypes.basic => [_field('username', 'Username'), _field('password', 'Password', secret: true)],
          AuthTypes.bearer => [_field('token', 'Token', secret: true)],
          AuthTypes.apikey => [
              _field('key', 'Key name', hint: 'X-API-Key'),
              _field('value', 'Value', secret: true),
              _choice('in', const [('header', 'Header'), ('query', 'Query param')], 'header'),
            ],
          AuthTypes.oauth2 => _oauth(context, a!),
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

  List<Widget> _oauth(BuildContext context, ApiAuth a) {
    final grant = a.v('grant_type', 'authorization_code');
    final code = grant != 'client_credentials';
    final t = _token;
    return [
      _choice('grant_type', const [('client_credentials', 'Client credentials'), ('authorization_code_with_pkce', 'Auth code + PKCE'), ('authorization_code', 'Auth code')], 'authorization_code'),
      if (!const {'client_credentials', 'authorization_code', 'authorization_code_with_pkce'}.contains(grant))
        DfBanner('Grant type "$grant" is not supported (preserved for export).', tone: DfTone.warning),
      if (code) _field('authUrl', 'Authorization URL', hint: 'https://provider.example/authorize'),
      _field('accessTokenUrl', 'Access token URL', hint: 'https://provider.example/token'),
      _field('clientId', 'Client ID'),
      _field('clientSecret', 'Client secret (optional for PKCE)', secret: true),
      _field('scope', 'Scope'),
      _choice('client_authentication', const [('header', 'Credentials as Basic header'), ('body', 'Credentials in body')], 'header'),
      _choice('addTokenTo', const [('header', 'Token in header'), ('queryParams', 'Token in query')], 'header'),
      _field('headerPrefix', 'Header prefix', hint: 'Bearer'),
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
              !_tokenLoaded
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
                  onPressed: _fetching ? null : _fetchToken,
                  icon: _fetching ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.key_rounded),
                  label: Text(_fetching ? 'Waiting for provider…' : 'Get new access token'),
                ),
                if (t != null)
                  TextButton(
                    onPressed: () async {
                      await ApiWorkspace.to.tokens.delete(widget.ownerId);
                      if (mounted) setState(() => _token = null);
                    },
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

/// Variable rows of an environment, globals or a collection (spec §4.2 VariableEntry): enabled flag, key,
/// value, secret flag with masked display and explicit reveal; missing secrets prompt for a value.
class VariablesEditor extends StatefulWidget {
  const VariablesEditor({super.key, required this.variables, required this.onChanged, this.idPrefix = 'var'});
  final List<VariableEntry> variables;
  final VoidCallback onChanged;
  final String idPrefix;

  @override
  State<VariablesEditor> createState() => _VariablesEditorState();
}

class _VariablesEditorState extends State<VariablesEditor> {
  final Map<String, (TextEditingController, TextEditingController)> _c = {};
  final Set<String> _revealed = {};

  @override
  void didUpdateWidget(covariant VariablesEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ids = widget.variables.map((v) => v.id).toSet();
    for (final id in _c.keys.where((k) => !ids.contains(k)).toList()) {
      final c = _c.remove(id)!;
      c.$1.dispose();
      c.$2.dispose();
    }
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.$1.dispose();
      c.$2.dispose();
    }
    super.dispose();
  }

  void _changed() {
    setState(() {});
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final vars = widget.variables;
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
        for (var i = 0; i < vars.length; i++) _row(context, i, vars[i]),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: ValueKey('${widget.idPrefix}-add'),
            onPressed: () {
              vars.add(VariableEntry());
              _changed();
            },
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add variable'),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, int i, VariableEntry v) {
    final (k, val) = _c.putIfAbsent(v.id, () => (TextEditingController(text: v.key), TextEditingController(text: v.value)));
    final hidden = v.secret && !_revealed.contains(v.id);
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
                  _changed();
                },
              ),
              Expanded(
                child: TextField(
                  key: ValueKey('${widget.idPrefix}-key-$i'),
                  controller: k,
                  style: AppTheme.mono(context),
                  decoration: const InputDecoration(labelText: 'Key', isDense: true),
                  onChanged: (s) {
                    v.key = s;
                    widget.onChanged();
                  },
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Variable actions',
                onSelected: (a) {
                  switch (a) {
                    case 'dup':
                      widget.variables.insert(i + 1, v.copy()
                        ..id = VariableEntry().id
                        ..secretRef = null);
                    case 'del':
                      widget.variables.removeAt(i);
                  }
                  _changed();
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
              key: ValueKey('${widget.idPrefix}-value-$i'),
              controller: val,
              obscureText: hidden,
              style: AppTheme.mono(context),
              decoration: InputDecoration(
                labelText: v.secret ? 'Secret value' : 'Value',
                isDense: true,
                errorText: missing ? 'Secret value missing: enter it' : null,
                suffixIcon: v.secret
                    ? IconButton(
                        key: ValueKey('${widget.idPrefix}-reveal-$i'),
                        tooltip: hidden ? 'Reveal value' : 'Hide value',
                        icon: Icon(hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                        onPressed: () => setState(() => hidden ? _revealed.add(v.id) : _revealed.remove(v.id)),
                      )
                    : null,
              ),
              onChanged: (s) {
                v.value = s;
                if (s.isNotEmpty) v.secretMissing = false;
                widget.onChanged();
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Row(
              children: [
                Checkbox(
                  key: ValueKey('${widget.idPrefix}-secret-$i'),
                  value: v.secret,
                  semanticLabel: 'Secret',
                  onChanged: (x) {
                    v.secret = x ?? false;
                    _changed();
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
