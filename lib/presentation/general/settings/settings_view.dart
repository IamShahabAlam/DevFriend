import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/app_info.dart';
import '../../../routes/app_pages.dart';
import '../../../app/service/service_handler/settings_store.dart';
import '../../../app/service/getx_service/session_manager.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_logo.dart';

/// APP-04 Settings & Privacy.
class SettingsView extends StatelessWidget {
  const SettingsView({super.key});

  @override
  Widget build(BuildContext context) {
    final s = SettingsStore.to;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              DfCard(
                child: Row(children: [
                  const DfLogo(size: 44, semanticLabel: null),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('DevFriend', style: context.tt.titleMedium),
                      Text('v${AppInfo.version} · No account · Local-first', style: context.tt.bodySmall),
                    ]),
                  ),
                  const DfStatusChip('Local', tone: DfTone.success),
                ]),
              ),
              const DfSectionHeader('Appearance'),
              DfCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text('Theme', style: context.tt.titleSmall),
                  const SizedBox(height: 8),
                  Obx(() => SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(value: 'system', label: Text('System'), icon: Icon(Icons.brightness_auto_outlined)),
                          ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode_outlined)),
                          ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode_outlined)),
                        ],
                        selected: {s.themeMode.value},
                        onSelectionChanged: (v) => s.setTheme(v.first),
                      )),
                  const SizedBox(height: 16),
                  _UnitRow(label: 'Speed unit', field: s.speedUnit.rx, options: const {'Mbps': 'Mbps', 'Kbps': 'Kbps'}, onSave: s.speedUnit.save),
                  _UnitRow(label: 'Distance unit', field: s.distanceUnit.rx, options: const {'km': 'Kilometres', 'mi': 'Miles'}, onSave: s.distanceUnit.save),
                  _UnitRow(label: 'Storage unit', field: s.storageUnit.rx, options: const {'decimal': 'GB (decimal)', 'binary': 'GiB (binary)'}, onSave: s.storageUnit.save),
                ]),
              ),
              const DfSectionHeader('Device & sessions'),
              DfListGroup(children: [
                Obx(() => DfTile(
                      title: 'Active sessions',
                      subtitle: '${SessionManager.to.sessions.length} running',
                      icon: Icons.bolt_rounded,
                      module: 'NET',
                      onTap: () => Get.toNamed(PageNames.sessions),
                    )),
                DfTile(title: 'Permission center', subtitle: 'Review access; nothing is requested until you use a tool', icon: Icons.verified_user_outlined, module: 'NET', onTap: () => Get.toNamed(PageNames.permissions)),
                DfTile(title: 'Developer settings', subtitle: 'Developer options & debugging guidance', icon: Icons.developer_mode_rounded, module: 'DEV', onTap: () => Get.toNamed(PageNames.devDeveloper)),
              ]),
              const DfSectionHeader('Local data & privacy'),
              DfListGroup(children: [
                DfTile(title: 'Storage & history', subtitle: 'Usage, clear history, delete module data, reset', icon: Icons.storage_rounded, module: 'KIT', onTap: () => Get.toNamed(PageNames.storage)),
                DfTile(title: 'Backup & restore', subtitle: 'Export or import a .devfriend.zip', icon: Icons.archive_outlined, module: 'KIT', onTap: () => Get.toNamed(PageNames.backup)),
              ]),
              const DfSectionHeader('Help & about'),
              DfListGroup(children: [
                DfTile(title: 'About & privacy', subtitle: 'How DevFriend handles your data', icon: Icons.info_outline_rounded, module: 'KIT', onTap: () => Get.toNamed(PageNames.about)),
                DfTile(
                  title: 'Open-source licenses',
                  subtitle: 'Third-party notices',
                  icon: Icons.gavel_rounded,
                  module: 'KIT',
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: 'DevFriend',
                    applicationVersion: AppInfo.version,
                    applicationIcon: const Padding(padding: EdgeInsets.all(8), child: DfLogo(size: 56, semanticLabel: null)),
                  ),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

class _UnitRow extends StatelessWidget {
  const _UnitRow({required this.label, required this.field, required this.options, required this.onSave});
  final String label;
  final Rx<String> field;
  final Map<String, String> options;
  final Future<void> Function(String) onSave;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Expanded(child: Text(label, style: context.tt.bodyMedium)),
        Obx(() => DropdownButton<String>(
              value: field.value,
              underline: const SizedBox.shrink(),
              items: [for (final e in options.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => v == null ? null : onSave(v),
            )),
      ]),
    );
  }
}
