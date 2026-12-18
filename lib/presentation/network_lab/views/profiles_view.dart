import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/network_lab/net_repositories.dart';
import '../../../domain/network_lab/net_draft.dart';
import 'net_widgets.dart';
import '../../../data/services/network_lab/network_lab_service.dart';

/// Asks for a profile name with inline validation. Returns null when cancelled.
Future<String?> promptProfileName({String initial = '', String title = 'Save network profile', String action = 'Save'}) =>
    showDialog<String>(context: Get.context!, builder: (_) => _ProfileNameDialog(initial: initial, title: title, action: action));

/// Owns its text controller, so it is disposed only after the dialog's exit transition has finished.
class _ProfileNameDialog extends StatelessWidget {
  const _ProfileNameDialog({required this.initial, required this.title, required this.action});
  final String initial;
  final String title;
  final String action;

  void _submit(BuildContext context, _ProfileNameDialogController c) {
    final name = c.validate();
    if (name != null) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => DfLocal<_ProfileNameDialogController>(
        create: () => _ProfileNameDialogController(initial),
        builder: (c) => AlertDialog(
          title: Text(title),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Stored on this device. Saving or loading a profile never starts a session.'),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('profile-name'),
                controller: c.text,
                autofocus: true,
                maxLength: NetProfilesRepository.maxNameLength,
                decoration: InputDecoration(labelText: 'Profile name', errorText: c.error),
                onSubmitted: (_) => _submit(context, c),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(onPressed: () => _submit(context, c), child: Text(action)),
          ],
        ),
      );
}

/// Local state of [_ProfileNameDialog]: the name field and its validation error.
class _ProfileNameDialogController extends GetxController {
  _ProfileNameDialogController(this._initial);
  final String _initial;
  late final TextEditingController text;
  String? error;

  @override
  void onInit() {
    super.onInit();
    text = TextEditingController(text: _initial);
  }

  /// Returns the trimmed name, or null (showing the error) when it is not valid.
  String? validate() {
    final e = NetProfilesRepository.validateName(text.text);
    if (e != null) {
      error = e;
      update();
      return null;
    }
    return text.text.trim();
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}

class ProfilesController extends GetxController {
  final svc = NetworkLabService.to;

  @override
  void onInit() {
    super.onInit();
    _init();
  }

  Future<void> _init() async {
    await svc.ready();
    final args = Get.arguments;
    if (args is Map && args['profileId'] is String) {
      final p = svc.profiles.firstWhereOrNull((e) => e.id == args['profileId']);
      if (p != null) WidgetsBinding.instance.addPostFrameCallback((_) => openMenu(p));
    }
  }

  void _backToOverview() {
    if (Get.previousRoute == PageNames.network) {
      Get.back<void>();
    } else {
      Get.offNamed<void>(PageNames.network);
    }
  }

  void usePreset(NetPreset p) {
    svc.setDraft(svc.draft.value.withPreset(p));
    DfFeedback.toast('${p.label} loaded into the draft (not started)');
    _backToOverview();
  }

  void useProfile(NetProfile p) {
    svc.useProfile(p);
    DfFeedback.toast('"${p.name}" loaded (not started)');
    _backToOverview();
  }

  Future<void> create() async {
    final d = svc.draft.value;
    final name = await promptProfileName(initial: d.profileName ?? '${d.preset.label} network');
    if (name == null) return;
    await _guard(() => svc.createProfile(name, d), 'Profile saved');
  }

  Future<void> rename(NetProfile p) async {
    final name = await promptProfileName(initial: p.name, title: 'Rename profile');
    if (name == null) return;
    await _guard(() => svc.updateProfile(p.id, name: name), 'Profile renamed');
  }

  Future<void> overwrite(NetProfile p) async {
    final ok = await DfFeedback.confirm('Update "${p.name}"?', 'Replace this profile\'s settings with the current Network Lab settings.', confirm: 'Update');
    if (ok) await _guard(() => svc.updateProfile(p.id, d: svc.draft.value), 'Profile updated');
  }

  Future<void> duplicate(NetProfile p) => _guard(() => svc.duplicateProfile(p.id), 'Profile duplicated');

  Future<void> delete(NetProfile p) async {
    final ok = await DfFeedback.confirm('Delete "${p.name}"?', 'This removes the saved profile from this device. A running session is not affected.', confirm: 'Delete', destructive: true);
    if (ok) await _guard(() => svc.deleteProfile(p.id), 'Profile deleted');
  }

  Future<void> _guard(Future<void> Function() f, String done) async {
    try {
      await f();
      DfFeedback.toast(done);
    } catch (e) {
      Logger.logs('Profile operation failed: $e');
      DfFeedback.toast('The profile could not be saved: $e', error: true);
    }
  }

  void openMenu(NetProfile p) {
    final ctx = Get.context!;
    showModalBottomSheet<void>(
      context: ctx,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sc) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(p.name, style: Theme.of(sc).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text('${p.draft.advancedSummary(svc.baseline.value)} · ${p.draft.scopeLabel}', style: Theme.of(sc).textTheme.bodySmall),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(sc);
                  useProfile(p);
                },
                icon: const Icon(Icons.download_done_rounded),
                label: const Text('Use profile (does not start)'),
              ),
              const SizedBox(height: 8),
              for (final (label, icon, action) in [
                ('Rename', Icons.edit_outlined, () => rename(p)),
                ('Update with current settings', Icons.save_as_outlined, () => overwrite(p)),
                ('Duplicate', Icons.copy_all_rounded, () => duplicate(p)),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(sc);
                      action();
                    },
                    icon: Icon(icon),
                    label: Text(label),
                  ),
                ),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: Theme.of(sc).colorScheme.error),
                onPressed: () {
                  Navigator.pop(sc);
                  delete(p);
                },
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('Delete'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ProfilesBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(ProfilesController.new);
}

/// NET-S05 Network profile library: built-in presets and saved profiles; nothing here starts a session.
class ProfilesView extends GetView<ProfilesController> {
  const ProfilesView({super.key});

  static String presetSummary(NetPreset p) => switch (p) {
        NetPreset.normal => 'Unlimited · 0 ms · 0% loss',
        NetPreset.slow => '1.5 Mbps down / 0.5 up · 150 ms · 1% loss',
        NetPreset.verySlow => '256 Kbps down / 128 up · 400 ms · 2% loss',
        NetPreset.offline => 'Block both directions',
        NetPreset.custom => '',
      };

  @override
  Widget build(BuildContext context) {
    final svc = controller.svc;
    return DfPage(
      title: 'Network profiles',
      toolId: 'net.profiles',
      bottom: DfPrimaryBar(children: [
        FilledButton.icon(key: const ValueKey('profile-new'), onPressed: controller.create, icon: const Icon(Icons.add_rounded), label: const Text('Save current settings')),
      ]),
      body: Obx(() {
        final list = svc.profiles.toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (svc.loadError.value != null) DfBanner(svc.loadError.value!, tone: DfTone.warning),
            Text('Profiles never auto-start a simulation. Loading one edits the Network Lab draft; Start applies it.', style: context.tt.bodySmall),
            const DfSectionHeader('Built-in presets'),
            DfListGroup(children: [
              for (final p in NetPreset.values.where((p) => p != NetPreset.custom))
                DfTile(module: 'NET', icon: Icons.speed_rounded, title: p.label, subtitle: presetSummary(p), trailing: const NetPill('Preset'), onTap: () => controller.usePreset(p)),
            ]),
            const DfSectionHeader('Your profiles'),
            if (!svc.loaded.value)
              const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
            else if (list.isEmpty)
              DfEmptyState(
                icon: Icons.bookmark_border_rounded,
                title: 'No saved profiles',
                message: 'Save your current configuration to reuse it later.',
                action: 'Save current',
                onAction: controller.create,
              )
            else
              DfListGroup(children: [
                for (final p in list)
                  DfTile(
                    module: 'NET',
                    icon: Icons.bookmark_rounded,
                    title: p.name,
                    subtitle: '${p.draft.advancedSummary(svc.baseline.value)}\nUpdated ${Format.relative(p.updatedAt)}',
                    trailing: IconButton(tooltip: 'Profile actions for ${p.name}', icon: const Icon(Icons.more_vert_rounded), onPressed: () => controller.openMenu(p)),
                    onTap: () => controller.openMenu(p),
                  ),
              ]),
          ],
        );
      }),
    );
  }
}
