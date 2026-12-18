import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../domain/platform/contracts/network_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/services/network_lab/network_lab_service.dart';

/// DevFriend's own package: excluded from shaping by default so its controls stay reachable.
const devFriendPackage = 'com.devcatstudios.devfriend';

class ScopeController extends GetxController {
  final svc = NetworkLabService.to;
  final apps = <VisibleApp>[].obs;
  final loading = true.obs;
  final error = RxnString();
  final query = ''.obs;
  final showSystem = false.obs;

  @override
  void onInit() {
    super.onInit();
    load();
  }

  Future<void> load() async {
    loading.value = true;
    error.value = null;
    try {
      await svc.ready();
      final list = List<VisibleApp>.of(await svc.engine.visibleApps());
      list.sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
      apps.assignAll(list.where((a) => a.packageName != devFriendPackage));
    } catch (e) {
      Logger.logs('visibleApps failed: $e');
      error.value = 'The app list could not be read from the system.';
    } finally {
      loading.value = false;
    }
  }

  List<VisibleApp> get filtered {
    final q = query.value.trim().toLowerCase();
    final selected = svc.draft.value.packages.toSet();
    return apps
        .where((a) => showSystem.value || !a.isSystem || selected.contains(a.packageName))
        .where((a) => q.isEmpty || a.label.toLowerCase().contains(q) || a.packageName.toLowerCase().contains(q))
        .toList();
  }

  void setAll(bool all) => svc.setDraft(svc.draft.value.withScope(allApps: all));

  void toggle(VisibleApp a, bool on) {
    final d = svc.draft.value;
    final pk = List<String>.of(d.packages);
    final labels = Map<String, String>.of(d.appLabels);
    if (on) {
      if (!pk.contains(a.packageName)) pk.add(a.packageName);
      labels[a.packageName] = a.label;
    } else {
      pk.remove(a.packageName);
      labels.remove(a.packageName);
    }
    svc.setDraft(d.withScope(packages: pk, appLabels: labels));
  }

  void removePackage(String p) {
    final d = svc.draft.value;
    svc.setDraft(d.withScope(packages: List.of(d.packages)..remove(p), appLabels: Map.of(d.appLabels)..remove(p)));
  }

  void clear() => svc.setDraft(svc.draft.value.withScope(packages: const [], appLabels: const {}));
}

class ScopeBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(ScopeController.new);
}

/// NET-S03 Scope picker: selected visible apps (default) or all eligible apps with an impact warning.
class ScopeView extends GetView<ScopeController> {
  const ScopeView({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = controller.svc;
    return DfPage(
      title: 'Target apps',
      subtitle: 'Network Lab · simulation scope',
      bottom: DfPrimaryBar(children: [FilledButton(onPressed: () => Get.back<void>(), child: const Text('Done'))]),
      body: Obx(() {
        final d = svc.draft.value;
        final visible = controller.filtered;
        final known = controller.apps.map((a) => a.packageName).toSet();
        final missing = d.packages.where((p) => !known.contains(p)).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<bool>(
              segments: const [ButtonSegment(value: false, label: Text('Selected apps')), ButtonSegment(value: true, label: Text('All eligible apps'))],
              selected: {d.allApps},
              onSelectionChanged: (s) => controller.setAll(s.first),
            ),
            const SizedBox(height: 12),
            const DfBanner(
              'DevFriend is excluded from the simulation so its controls stay reachable. Its own speed test therefore measures your normal connection (a baseline), not the simulated one. Use a separate app to measure shaped traffic.',
              tone: DfTone.info,
            ),
            const SizedBox(height: 12),
            if (d.allApps)
              const DfBanner(
                'Every eligible app (except DevFriend) will be affected, including background sync, messaging and other services. Use only on a device you are authorised to test.',
                tone: DfTone.warning,
                title: 'Impact warning',
              )
            else ...[
              TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Search visible apps'),
                onChanged: (v) => controller.query.value = v,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('${d.packages.length} selected', style: context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  TextButton(onPressed: d.packages.isEmpty ? null : controller.clear, child: const Text('Clear')),
                  FilterChip(label: const Text('Show system apps'), selected: controller.showSystem.value, onSelected: (v) => controller.showSystem.value = v),
                ],
              ),
              if (d.packages.isEmpty) Text('Select at least one app to start a simulation.', style: context.tt.bodySmall?.copyWith(color: context.df.warning)),
              const SizedBox(height: 8),
              if (controller.loading.value)
                const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
              else if (controller.error.value != null)
                DfEmptyState(icon: Icons.error_outline_rounded, title: 'Could not load apps', message: controller.error.value!, action: 'Retry', onAction: controller.load)
              else if (controller.apps.isEmpty)
                const DfEmptyState(
                  icon: Icons.apps_outage_rounded,
                  title: 'No apps visible',
                  message: 'The system did not list any apps DevFriend can target. Android limits which installed apps are visible to other apps, and this platform may not support per-app simulation.',
                )
              else if (visible.isEmpty)
                const DfEmptyState(icon: Icons.search_off_rounded, title: 'No matching apps', message: 'Try another name or package, or show system apps.')
              else
                DfListGroup(children: [
                  for (final a in visible)
                    CheckboxListTile(
                      key: ValueKey('app-${a.packageName}'),
                      value: d.packages.contains(a.packageName),
                      onChanged: (v) => controller.toggle(a, v ?? false),
                      secondary: a.icon == null ? const Icon(Icons.android_rounded) : Image.memory(_bytes(a.icon!), width: 32, height: 32, gaplessPlayback: true),
                      title: Text(a.label),
                      subtitle: Text('${a.packageName}${a.isSystem ? ' · system' : ''}', style: context.tt.bodySmall),
                    ),
                ]),
              if (missing.isNotEmpty) ...[
                const DfSectionHeader('Selected but not visible now'),
                DfListGroup(children: [
                  for (final p in missing)
                    DfTile(
                      title: d.appLabels[p] ?? p,
                      subtitle: '$p · not in the current visible-app list (uninstalled or hidden by package visibility)',
                      trailing: IconButton(tooltip: 'Remove $p', icon: const Icon(Icons.close_rounded), onPressed: () => controller.removePackage(p)),
                    ),
                ]),
              ],
              const SizedBox(height: 12),
              Text('Only apps visible to DevFriend under Android package-visibility rules are listed. Work-profile apps and traffic the OS exempts from VPNs cannot be targeted.', style: context.tt.bodySmall),
            ],
          ],
        );
      }),
    );
  }
}

/// Converts the contract's `List<int>` icon bytes for Image.memory.
Uint8List _bytes(List<int> b) => b is Uint8List ? b : Uint8List.fromList(b);
