import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../data/repositories/api_lab/api_workspace.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/postman_cloud.dart';
import '../../../data/services/api_lab/postman_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Sync state labels (text always carries the meaning)

/// Label, tone and icon of a record's Postman state. null link = local only.
(String, DfTone, IconData) cloudStateOf(CloudLink? l) {
  if (l == null) return ('Local only', DfTone.neutral, Icons.phone_android_rounded);
  if (l.state == CloudState.conflict) return ('Conflict', DfTone.error, Icons.call_split_rounded);
  if (l.state == CloudState.remoteDeleted) return ('Deleted in Postman', DfTone.warning, Icons.cloud_off_rounded);
  if (l.hasLocalChanges) return ('Local changes', DfTone.warning, Icons.edit_note_rounded);
  return ('Synced', DfTone.success, Icons.cloud_done_rounded);
}

class CloudStateChip extends StatelessWidget {
  const CloudStateChip(this.link, {super.key});
  final CloudLink? link;

  @override
  Widget build(BuildContext context) {
    final (label, tone, icon) = cloudStateOf(link);
    return DfStatusChip(label, key: const ValueKey('api-cloud-state'), tone: tone, icon: icon);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Save decision

enum SaveDecision { saveLocally, saveToPostman, discard, keepEditing }

/// "Save changes to “{name}”?" — used by Save on a changed request and by every way of leaving it.
/// Dismissing the sheet means Keep editing.
Future<SaveDecision> showSaveDecisionSheet(
  BuildContext context, {
  required String name,
  required bool canDiscard,
  bool publishAvailable = false,
  String? publishNote,
  bool sentToTarget = false,
  bool linked = false,
}) async {
  final r = await showModalBottomSheet<SaveDecision>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          key: const ValueKey('api-save-decision'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Save changes to “$name”?', style: c.tt.titleMedium),
            const SizedBox(height: 8),
            Text(
              linked
                  ? 'Save locally keeps the change on this phone only (shown as Local changes). Postman is changed only by Save to Postman, after a final confirmation.'
                  : 'Save locally keeps the change on this phone only. Nothing is uploaded.',
              style: c.tt.bodySmall,
            ),
            if (sentToTarget && canDiscard) ...[
              const SizedBox(height: 8),
              const DfBanner('Discarding only resets this editor. Requests you already sent may have changed the system you tested; that cannot be undone here.', tone: DfTone.warning),
            ],
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const ValueKey('api-decision-local'),
              onPressed: () => Navigator.pop(c, SaveDecision.saveLocally),
              icon: const Icon(Icons.save_rounded),
              label: const Text('Save locally'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('api-decision-postman'),
              onPressed: publishAvailable ? () => Navigator.pop(c, SaveDecision.saveToPostman) : null,
              icon: const Icon(Icons.cloud_upload_rounded),
              label: const Text('Save to Postman…'),
            ),
            if (!publishAvailable && publishNote != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(publishNote, style: c.tt.bodySmall)),
            const SizedBox(height: 8),
            if (canDiscard)
              OutlinedButton.icon(
                key: const ValueKey('api-decision-discard'),
                style: OutlinedButton.styleFrom(foregroundColor: c.df.error),
                onPressed: () => Navigator.pop(c, SaveDecision.discard),
                icon: const Icon(Icons.undo_rounded),
                label: const Text('Discard changes'),
              ),
            TextButton(key: const ValueKey('api-decision-keep'), onPressed: () => Navigator.pop(c, SaveDecision.keepEditing), child: const Text('Keep editing')),
          ],
        ),
      ),
    ),
  );
  return r ?? SaveDecision.keepEditing;
}

// ─────────────────────────────────────────────────────────────────────────────
// Final confirmation

/// The explicit, per-change confirmation. Returns true only when Confirm save was tapped (once).
Future<bool> showPublishConfirmSheet(BuildContext context, PublishReview review) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => _PublishConfirm(review: review),
  );
  return r ?? false;
}

class _PublishConfirm extends StatelessWidget {
  const _PublishConfirm({required this.review});
  final PublishReview review;

  @override
  Widget build(BuildContext context) {
    final r = review;
    final p = r.plan;
    final a = r.account;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
        child: Column(
          key: const ValueKey('api-publish-confirm'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                children: [
                  Text('Save this request to Postman?', style: context.tt.titleMedium),
                  const SizedBox(height: 8),
                  _kv(context, 'Account', '${a.display}${a.email.isEmpty ? '' : ' · ${a.email}'}'),
                  _kv(context, 'Workspace', r.workspaceName),
                  _kv(context, 'Collection', r.collectionName),
                  _kv(context, 'Folder', r.folderName ?? 'Collection root'),
                  _kv(context, 'Request', r.requestName),
                  _kv(context, 'Action', r.actionLabel),
                  const DfSectionHeader('Changes', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
                  if (p.changes.isEmpty) Text('No field changes.', style: context.tt.bodySmall),
                  for (final ch in p.changes) _change(context, ch),
                  for (final b in p.blockers) Padding(padding: const EdgeInsets.only(top: 8), child: DfBanner(b, tone: DfTone.error, title: 'Cannot save to Postman')),
                  for (final n in p.notes) Padding(padding: const EdgeInsets.only(top: 8), child: DfBanner(n, tone: DfTone.info)),
                  const SizedBox(height: 8),
                  Text(
                    'Only this request is written. Sibling requests, folders, scripts elsewhere, environments and globals are not changed. Resolved variable values, local values, test responses and history are never uploaded. Secret values are masked here.',
                    style: context.tt.bodySmall,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 12,
                runSpacing: 0,
                children: [
                  TextButton(key: const ValueKey('api-publish-cancel'), onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                  DfLocal<_PublishConfirmController>(
                    create: _PublishConfirmController.new,
                    builder: (c) => FilledButton.icon(
                      key: const ValueKey('api-publish-ok'),
                      onPressed: !p.canPublish || c.tapped
                          ? null
                          : () {
                              c.tap();
                              Navigator.pop(context, true);
                            },
                      icon: const Icon(Icons.cloud_upload_rounded),
                      label: const Text('Confirm save'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _kv(BuildContext context, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Wrap(spacing: 8, children: [Text('$k:', style: context.tt.bodySmall), Text(v, style: context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600))]),
      );

  Widget _change(BuildContext context, FieldChange ch) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(border: Border.all(color: context.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(ch.field, style: context.tt.titleSmall),
            const SizedBox(height: 4),
            Text('Before', style: context.tt.bodySmall),
            Text(ch.before, style: AppTheme.mono(context)),
            const SizedBox(height: 4),
            Text('After', style: context.tt.bodySmall),
            Text(ch.after, style: AppTheme.mono(context)),
          ],
        ),
      );
}

/// Local state of [_PublishConfirm]: Confirm save works only once.
class _PublishConfirmController extends GetxController {
  bool tapped = false;

  void tap() {
    tapped = true;
    update();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Conflict

enum ConflictResolution { usePostman, keepLocal }

/// Three-way comparison: last synced copy, this phone, Postman now. Nothing is lost without the explicit
/// "Use Postman version" (which replaces the phone copy) choice.
Future<ConflictResolution?> showConflictSheet(BuildContext context, {required String name, required List<ThreeWayRow> rows}) {
  return showModalBottomSheet<ConflictResolution>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => _ConflictSheet(name: name, rows: rows),
  );
}

class _ConflictSheet extends StatelessWidget {
  const _ConflictSheet({required this.name, required this.rows});
  final String name;
  final List<ThreeWayRow> rows;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
        child: DfLocal<_ConflictSheetController>(create: _ConflictSheetController.new, builder: (c) => ListView(
          key: const ValueKey('api-conflict'),
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text('“$name” changed in Postman and on this phone', style: context.tt.titleMedium),
            const SizedBox(height: 8),
            Text('${rows.length} field${rows.length == 1 ? '' : 's'} differ. Nothing has been overwritten.', style: context.tt.bodySmall),
            const SizedBox(height: 12),
            if (c.review)
              for (final r in rows) _row(context, r)
            else
              OutlinedButton.icon(key: const ValueKey('api-conflict-review'), onPressed: c.showReview, icon: const Icon(Icons.compare_arrows_rounded), label: const Text('Review changes')),
            const SizedBox(height: 12),
            FilledButton(
              key: const ValueKey('api-conflict-postman'),
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (d) => AlertDialog(
                    title: const Text('Replace the phone copy?'),
                    content: const Text('The changes on this phone will be replaced by the Postman version. This cannot be undone.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                      FilledButton(key: const ValueKey('api-conflict-postman-ok'), onPressed: () => Navigator.pop(d, true), child: const Text('Use Postman version')),
                    ],
                  ),
                );
                if (ok == true && context.mounted) Navigator.pop(context, ConflictResolution.usePostman);
              },
              child: const Text('Use Postman version'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(key: const ValueKey('api-conflict-local'), onPressed: () => Navigator.pop(context, ConflictResolution.keepLocal), child: const Text('Keep local copy')),
            const SizedBox(height: 4),
            Text('Keep local copy leaves your version on this phone (shown as Local changes); you can save it to Postman later with a new confirmation.', style: context.tt.bodySmall),
          ],
        )),
      ),
    );
  }

  Widget _row(BuildContext context, ThreeWayRow r) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(border: Border.all(color: context.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(r.field, style: context.tt.titleSmall),
            for (final (label, value, changed) in [('Last synced', r.base, false), ('This phone', r.local, r.localChanged), ('Postman now', r.remote, r.remoteChanged)]) ...[
              const SizedBox(height: 4),
              Text('$label${changed ? ' (changed)' : ''}', style: context.tt.bodySmall),
              Text(value, style: AppTheme.mono(context)),
            ],
          ],
        ),
      );
}

/// Local state of [_ConflictSheet]: whether the field-by-field review is shown.
class _ConflictSheetController extends GetxController {
  bool review = false;

  void showReview() {
    review = true;
    update();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Workspaces, destination, local values

/// Multi-select with Select all. Returns null when cancelled.
Future<List<String>?> showWorkspacePicker(BuildContext context, List<RemoteWorkspace> all, Set<String> selected) {
  final chosen = <String>{...selected}.obs;
  return showDialog<List<String>>(
    context: context,
    builder: (d) => Obx(
      () => AlertDialog(
        title: const Text('Choose workspaces'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              CheckboxListTile(
                key: const ValueKey('api-ws-all'),
                value: chosen.length == all.length && all.isNotEmpty,
                title: const Text('Select all'),
                onChanged: (v) {
                  chosen.clear();
                  if (v == true) chosen.addAll(all.map((w) => w.id));
                },
              ),
              const Divider(),
              for (final w in all)
                CheckboxListTile(
                  key: ValueKey('api-ws-${w.id}'),
                  value: chosen.contains(w.id),
                  title: Text(w.name),
                  subtitle: w.type.isEmpty ? null : Text(w.type),
                  onChanged: (v) => v == true ? chosen.add(w.id) : chosen.remove(w.id),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('api-ws-ok'), onPressed: chosen.isEmpty ? null : () => Navigator.pop(d, [for (final w in all) if (chosen.contains(w.id)) w.id]), child: const Text('Import')),
        ],
      ),
    ),
  );
}

/// Where to create a request in Postman: a collection (root) or folder synced from [accountId].
Future<PublishDestination?> pickPostmanDestination(BuildContext context, String accountId) {
  final ws = ApiWorkspace.to;
  final tiles = <(String, String?, String, int)>[];
  for (final col in ws.linkedCollections(accountId)..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()))) {
    if (col.cloud!.state == CloudState.remoteDeleted) continue;
    tiles.add((col.id, null, col.name, 0));
    void walk(String? parent, int depth) {
      for (final ch in ws.children(col.id, parent)) {
        final f = ch.folder;
        if (f == null || f.cloud == null || f.cloud!.state == CloudState.remoteDeleted) continue;
        tiles.add((col.id, f.id, f.name, depth));
        walk(f.id, depth + 1);
      }
    }

    walk(null, 1);
  }
  return showModalBottomSheet<PublishDestination>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 4), child: Text('Create in Postman', style: c.tt.titleMedium)),
            Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Choose a collection or folder synced from your Postman account.', style: c.tt.bodySmall)),
            if (tiles.isEmpty) const ListTile(title: Text('No synced collections. Sync first, or save the request on this phone.')),
            for (final (colId, folderId, name, depth) in tiles)
              ListTile(
                key: ValueKey('api-dest-${folderId ?? colId}'),
                contentPadding: EdgeInsets.only(left: 16.0 + 16 * depth.clamp(0, 6), right: 16),
                leading: Icon(folderId == null ? Icons.folder_special_rounded : Icons.folder_outlined),
                title: Text(name),
                subtitle: folderId == null ? const Text('Collection root') : null,
                onTap: () => Navigator.pop(c, PublishDestination(collectionId: colId, folderId: folderId)),
              ),
          ],
        ),
      ),
    ),
  );
}

/// Sets (non-null) or clears (empty result `('', false)`) this phone's local value. null = cancelled.
Future<(String?, bool)?> showLocalValueDialog(BuildContext context, VariableEntry v) =>
    showDialog<(String?, bool)>(context: context, builder: (d) => _LocalValueDialog(v));

/// Sets or clears this phone's local value of one variable.
class _LocalValueDialog extends StatelessWidget {
  const _LocalValueDialog(this.v);
  final VariableEntry v;

  @override
  Widget build(BuildContext context) => DfLocal<_LocalValueDialogController>(create: () => _LocalValueDialogController(v), builder: (lc) => _dialog(context, lc));

  Widget _dialog(BuildContext context, _LocalValueDialogController lc) {
    final d = context;
    final c = lc.text;
    return AlertDialog(
        title: Text('Local value of “${v.key}”'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Used on this phone only. Nothing is uploaded.', style: d.tt.bodySmall),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('api-local-value'),
              controller: c,
              autofocus: true,
              obscureText: lc.obscure,
              autocorrect: false,
              enableSuggestions: false,
              style: AppTheme.mono(d),
              decoration: InputDecoration(
                labelText: 'Local value',
                suffixIcon: IconButton(tooltip: lc.obscure ? 'Show value' : 'Hide value', icon: Icon(lc.obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded), onPressed: lc.toggleObscure),
              ),
            ),
          ],
        ),
        actions: [
          if (v.hasLocalValue) TextButton(key: const ValueKey('api-local-clear'), onPressed: () => Navigator.pop(d, (null, true)), child: const Text('Clear local value')),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('api-local-ok'), onPressed: () => Navigator.pop(d, (c.text, true)), child: const Text('Set')),
        ],
      );
  }
}

/// Local state of [_LocalValueDialog]. Owns the text controller, so it is disposed only after the
/// dialog's closing animation.
class _LocalValueDialogController extends GetxController {
  _LocalValueDialogController(this.v);
  final VariableEntry v;
  late final TextEditingController text;
  late bool obscure;

  @override
  void onInit() {
    super.onInit();
    text = TextEditingController(text: v.localValue ?? '');
    obscure = v.secret || v.localHint != null;
  }

  void toggleObscure() {
    obscure = !obscure;
    update();
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}

/// Read-only list of shared variables of a Postman-linked scope, with this phone's local values.
class LinkedVariablesList extends StatelessWidget {
  const LinkedVariablesList({super.key, required this.variables, required this.onSetLocal, this.onAdd});
  final List<VariableEntry> variables;
  final ValueChanged<VariableEntry> onSetLocal;

  /// Adds a variable that exists on this phone only.
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (variables.isEmpty) Text('No variables.', style: context.tt.bodySmall),
        for (final v in variables)
          Container(
            key: ValueKey('api-linked-var-${v.key}'),
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
            decoration: BoxDecoration(border: Border.all(color: context.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        Text(v.key, style: AppTheme.mono(context).copyWith(fontWeight: FontWeight.w600)),
                        if (!v.enabled) const DfStatusChip('Disabled'),
                        if (v.secret) const DfStatusChip('Secret', icon: Icons.lock_rounded),
                        if (v.extra['removedInPostman'] == true) const DfStatusChip('Removed in Postman', tone: DfTone.warning),
                        if (v.extra['localOnly'] == true) const DfStatusChip('Local only'),
                      ]),
                      if (v.extra['localOnly'] != true) Text('Shared: ${_shared(v)}', style: context.tt.bodySmall),
                      Text(
                        v.hasLocalValue ? 'This phone: ${v.localHint ?? (v.localValue == null ? 'set' : secretHint(v.localValue!))} (used when sending)' : (v.sharedValueUnavailable && v.enabled ? 'This phone: not set (requests using it are blocked)' : 'This phone: not set'),
                        style: context.tt.bodySmall?.copyWith(color: !v.hasLocalValue && v.sharedValueUnavailable && v.enabled ? context.df.error : null),
                      ),
                    ],
                  ),
                ),
                TextButton(key: ValueKey('api-set-local-${v.key}'), onPressed: () => onSetLocal(v), child: Text(v.hasLocalValue ? 'Change' : 'Set local value')),
              ],
            ),
          ),
        if (onAdd != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(key: const ValueKey('api-linked-add'), onPressed: onAdd, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add local variable')),
          ),
      ],
    );
  }

  static String _shared(VariableEntry v) {
    if (v.secret && v.secretMissing) return 'not available (vault or secret value stays in Postman)';
    if (v.valueKind == ValueKind.nullValue) return 'null';
    if (v.valueKind == ValueKind.missing) return 'no value';
    if (v.secret) return secretHint(v.value);
    if (v.value.isEmpty) return '"" (empty)';
    return v.value.length > 80 ? '${v.value.substring(0, 80)}…' : v.value;
  }
}

/// Text field for a masked API key (never shown in logs; pasting is the expected input).
class ApiKeyField extends StatelessWidget {
  const ApiKeyField({super.key, required this.controller, this.onSubmitted});
  final TextEditingController controller;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return DfLocal<ApiKeyFieldController>(
      create: ApiKeyFieldController.new,
      builder: (c) => TextField(
        key: const ValueKey('api-postman-key'),
        controller: controller,
        obscureText: c.obscure,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.visiblePassword,
        style: AppTheme.mono(context),
        onSubmitted: (_) => onSubmitted?.call(),
        decoration: InputDecoration(
          labelText: 'Postman API key',
          hintText: 'PMAK-…',
          suffixIcon: IconButton(tooltip: c.obscure ? 'Show key' : 'Hide key', icon: Icon(c.obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded), onPressed: c.toggleObscure),
        ),
      ),
    );
  }
}

/// Local state of [ApiKeyField]: whether the key is masked.
class ApiKeyFieldController extends GetxController {
  bool obscure = true;

  void toggleObscure() {
    obscure = !obscure;
    update();
  }
}

/// Request row label for a linked request whose state needs attention (null when there is nothing to say).
Widget? cloudAttentionChip(ApiRequest r) {
  final l = r.cloud;
  if (l == null) return null;
  final (label, tone, icon) = cloudStateOf(l);
  if (label == 'Synced') return null;
  return DfStatusChip(label, tone: tone, icon: icon);
}

// ─────────────────────────────────────────────────────────────────────────────
// Rollback of local changes

/// Review of one record's local changes with the option to discard them. True when the user confirmed.
Future<bool> showRollbackSheet(BuildContext context, RollbackPreview p) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
        child: ListView(
          key: const ValueKey('api-rollback'),
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Row(children: [Expanded(child: Text('Local changes to “${p.name}”', style: c.tt.titleMedium)), const SizedBox(width: 8), CloudStateChip(p.link)]),
            const SizedBox(height: 8),
            if (!p.restorable)
              const DfBanner('This phone has no copy of the last synced version. It is downloaded with the next sync.', tone: DfTone.warning)
            else if (p.changes.isEmpty)
              Text('No visible field differs from the last synced version.', style: c.tt.bodySmall)
            else
              for (final ch in p.changes)
                Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(border: Border.all(color: c.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(ch.field, style: c.tt.titleSmall),
                      const SizedBox(height: 4),
                      DfPair(_side(c, 'This phone', ch.before, c.df.error), _side(c, 'Last synced', ch.after, c.df.success)),
                    ],
                  ),
                ),
            if (p.hasDraft) Text('The unsaved draft of this request is discarded too.', style: c.tt.bodySmall),
            if (p.link.state == CloudState.conflict) Text('The newer Postman version arrives with the next sync.', style: c.tt.bodySmall),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(key: const ValueKey('api-rollback-cancel'), onPressed: () => Navigator.pop(c, false), child: const Text('Keep changes')),
                FilledButton.icon(
                  key: const ValueKey('api-rollback-start'),
                  style: FilledButton.styleFrom(backgroundColor: c.df.error, foregroundColor: c.cs.onError),
                  onPressed: () async {
                    final ok = await DfFeedback.confirm('Roll back local changes?', 'The changes to “${p.name}” on this phone are discarded. This cannot be undone. Postman and your other items are not touched.', confirm: 'Roll back', destructive: true);
                    if (ok && c.mounted) Navigator.pop(c, true);
                  },
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  label: const Text('Roll back'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  return r ?? false;
}

Widget _side(BuildContext c, String label, String value, Color color) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [Text(label, style: c.tt.labelSmall?.copyWith(color: color)), Text(value, style: AppTheme.mono(c, size: 12.5))],
    );

/// What a finished rollback tells the user.
String rollbackMessage(RollbackResult r) => switch (r) {
      RollbackResult.restored => 'Restored the last synced version',
      RollbackResult.needsSync => 'Local changes dropped. Sync to download the Postman version.',
      RollbackResult.notLinked => 'This item is no longer linked to Postman',
    };
