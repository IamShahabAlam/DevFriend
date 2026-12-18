import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart' hide OverlayState;
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';

import '../../../routes/navigation.dart';
import '../../../routes/app_pages.dart';
import '../../../domain/platform/capability.dart';
import '../../../domain/platform/contracts/inspector_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/ui_inspector/ui_store.dart';
import '../../../data/services/ui_inspector/inspector_session.dart';
import '../../../domain/ui_inspector/image_codec.dart';
import 'common.dart';
import 'settings_guides.dart';

/// UI-S01 Inspector home + UI-S02 floating toolbox launcher (Android), Open Screenshot everywhere.
class InspectorHomeController extends GetxController with WidgetsBindingObserver {
  InspectorHomeController(this.engine);

  final InspectorEngine engine;
  final support = Rxn<InspectorSupport>();
  final loading = true.obs;
  final busy = false.obs;
  final message = RxnString(); // last actionable error
  final tool = OverlayTool.ruler.obs;
  final referencePath = RxnString();
  final referenceName = RxnString();

  InspectorSessionController get session => InspectorSessionController.to;
  Rx<InspectorEvent> get state => session.state;

  bool get overlaySupported => support.value != null && support.value!.overlay.status != CapabilityStatus.notSupported;
  bool get overlayGranted => support.value?.overlay.usable ?? false;
  bool get running => session.isActive;
  bool get captureActive => state.value.state == OverlayState.captureActive;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The user may have granted the overlay permission in Settings: re-check on return.
    if (state == AppLifecycleState.resumed) refreshSupport();
  }

  Future<void> _init() async {
    try {
      await UiInspectorStore.to.ensureReady();
      tool.value = OverlayTool.values.firstWhereOrNull((t) => t.name == UiInspectorStore.to.prefs.overlayTool.value) ?? OverlayTool.ruler;
    } catch (e) {
      Logger.logs('Inspector home prefs: $e');
    }
    await refreshSupport();
    await session.reconcile();
  }

  Future<void> refreshSupport() async {
    try {
      support.value = await engine.support();
    } catch (e) {
      Logger.logs('Inspector support failed: $e');
      support.value = const InspectorSupport(
        overlay: Capability(CapabilityStatus.notSupported, reason: 'The floating toolbox could not be checked on this device. Screenshot tools are available.'),
        capture: Capability(CapabilityStatus.notSupported),
      );
    } finally {
      loading.value = false;
    }
  }

  Future<void> selectTool(OverlayTool t) async {
    tool.value = t;
    try {
      await UiInspectorStore.to.prefs.overlayTool.save(t.name);
    } catch (e) {
      Logger.logs('save overlay tool: $e');
    }
  }

  Future<void> requestOverlayPermission() async {
    try {
      final opened = await engine.requestOverlayPermission();
      if (!opened) {
        message.value = 'Settings could not be opened. Open Settings > Apps > DevFriend > Display over other apps (or "Appear on top") and allow it.';
      }
    } catch (e) {
      Logger.logs('requestOverlayPermission: $e');
      message.value = 'Settings could not be opened. Open Settings > Apps > DevFriend > Display over other apps and allow it.';
    }
  }

  /// Copies a user-selected reference image into app-private storage for the native overlay.
  Future<void> pickReference() async {
    try {
      final picked = await ImageInput.pick();
      if (picked == null) return;
      busy.value = true;
      final img = await ImageCodec.decode(picked.bytes, name: picked.name); // validates format and budget
      final png = await ImageCodec.encodePng(img.width, img.height, img.rgba); // orientation baked, metadata stripped
      final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/ui_inspector');
      if (!await dir.exists()) await dir.create(recursive: true);
      final f = File('${dir.path}/overlay_reference.png');
      await f.writeAsBytes(png, flush: true);
      referencePath.value = f.path;
      referenceName.value = '${picked.name} · ${img.dimensions}';
    } catch (e) {
      Logger.logs('pickReference: $e');
      DfFeedback.toast(ImageInput.errorText(e), error: true);
    } finally {
      busy.value = false;
    }
  }

  Future<void> start() async {
    message.value = null;
    if (!overlayGranted) {
      await refreshSupport();
      if (!overlayGranted) {
        message.value = inspectorErrorText('OVERLAY_PERMISSION');
        return;
      }
    }
    if (tool.value == OverlayTool.reference && referencePath.value == null) {
      message.value = 'Choose a reference image first.';
      return;
    }
    busy.value = true;
    try {
      final prefs = UiInspectorStore.to.prefs;
      final res = await engine.start(OverlayOptions(
        initialTool: tool.value,
        gridSpacingDp: prefs.gridSpacing.value.round().clamp(2, 200),
        gridColumns: prefs.gridColumns.value,
        gridColor: prefs.gridColor.value,
        gridOpacity: prefs.gridOpacity.value,
        magnification: prefs.magnification.value.clamp(2, 8),
        referenceImagePath: referencePath.value,
        referenceOpacity: prefs.referenceOpacity.value,
      ));
      switch (res) {
        case Ok():
          final up = await session.handleStarted(tool.value);
          if (!up) {
            final err = state.value.error;
            message.value = err == null ? 'The floating toolbox did not start. Try again.' : inspectorErrorText(err);
          } else if (overlayToolNeedsCapture(tool.value)) {
            await requestCapture();
          }
        case Err(:final message, :final code):
          this.message.value = code == null || inspectorErrorText(code) == code ? message : inspectorErrorText(code);
      }
    } catch (e) {
      Logger.logs('Inspector start: $e');
      message.value = 'The floating toolbox could not start.';
    } finally {
      busy.value = false;
      await refreshSupport();
    }
  }

  Future<void> requestCapture() async {
    message.value = null;
    busy.value = true;
    try {
      final res = await engine.requestCapture();
      if (res case Err(:final message, :final code)) {
        this.message.value = code == null ? message : inspectorErrorText(code);
      }
    } catch (e) {
      Logger.logs('requestCapture: $e');
      message.value = 'Screen capture could not be requested.';
    } finally {
      busy.value = false;
      await session.reconcile();
      await refreshSupport();
    }
  }

  Future<void> stop() async {
    busy.value = true;
    try {
      await session.stop();
    } catch (e) {
      Logger.logs('Inspector stop: $e');
      message.value = 'Stop failed: the overlay may still be visible. Use the notification Stop action.';
    } finally {
      busy.value = false;
      await refreshSupport();
    }
  }
}

class InspectorHomeBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(() => InspectorHomeController(Get.find<InspectorEngine>()));
}

class InspectorHomeView extends GetView<InspectorHomeController> {
  const InspectorHomeView({super.key});

  static const _inspectTools = [
    ('ui.ruler', 'Ruler', 'Measure distances', Icons.straighten_rounded),
    ('ui.picker', 'Color picker', 'Sample rendered pixels', Icons.colorize_rounded),
    ('ui.grid', 'Grid', 'Alignment guides & spacing', Icons.grid_on_rounded),
    ('ui.magnifier', 'Magnifier', 'Inspect tiny details', Icons.zoom_in_rounded),
    ('ui.contrast', 'Contrast', 'Check colour readability', Icons.contrast_rounded),
    ('ui.reference', 'Reference', 'Compare a reference overlay', Icons.layers_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'UI Inspector',
      toolId: 'ui.home',
      bottom: DfPrimaryBar(children: [
        FilledButton.icon(
          onPressed: () => Get.toNamed(PageNames.uiWorkspace, arguments: 'ruler'),
          icon: const Icon(Icons.image_outlined),
          label: const Text('Open screenshot'),
        ),
      ]),
      body: Obx(() {
        final accent = context.df.module('UI');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DfCard(
              color: accent.bg,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('VISUAL INSPECTION', style: context.tt.labelSmall?.copyWith(color: accent.fg, letterSpacing: 1.2, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text('Details matter.', style: context.tt.headlineSmall),
                const SizedBox(height: 4),
                Text('Measure, sample, align and compare screens without integrating the app under test.', style: context.tt.bodyMedium),
              ]),
            ),
            const SizedBox(height: 16),
            if (controller.loading.value)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (!controller.overlaySupported) ...[
              DfCapabilityBanner(controller.support.value?.overlay ?? InspectorSupport.unsupported.overlay, feature: 'Floating toolbox'),
              const SizedBox(height: 8),
              Text('All screenshot-based tools below work on this device: ruler, colour picker, grid, magnifier, reference overlay, contrast, comparison and annotation.',
                  style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
            ] else
              const _ToolboxCard(),
            const SizedBox(height: 12),
            // Wrap, not a Row of Expanded buttons: the labels must fit at 320 px and 200% text.
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                onPressed: () => Get.toNamed(PageNames.uiWorkspace, arguments: 'ruler'),
                icon: const Icon(Icons.image_outlined),
                label: const Text('Open screenshot'),
              ),
              FilledButton.tonalIcon(
                onPressed: () => AppNav.openToolId('ui.colors'),
                icon: const Icon(Icons.palette_outlined),
                label: const Text('Colour history'),
              ),
            ]),
            const DfSectionHeader('Inspect a screenshot'),
            LayoutBuilder(builder: (context, c) {
              final cols = c.maxWidth >= 520 ? 3 : 2;
              final w = (c.maxWidth - (cols - 1) * 8) / cols;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                for (final t in _inspectTools)
                  SizedBox(
                    width: w,
                    child: DfCard(
                      padding: const EdgeInsets.all(12),
                      onTap: () => AppNav.openToolId(t.$1),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        DfIconBadge(t.$4, module: 'UI', size: 36),
                        const SizedBox(height: 8),
                        Text(t.$2, style: context.tt.titleSmall),
                        Text(t.$3, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                      ]),
                    ),
                  ),
              ]);
            }),
            const DfSectionHeader('More tools'),
            DfListGroup(children: [
              DfTile(title: 'Compare screenshots', subtitle: 'Side-by-side, wipe, pixel difference', icon: Icons.compare_rounded, module: 'UI', onTap: () => AppNav.openToolId('ui.compare')),
              DfTile(title: 'Annotate screenshot', subtitle: 'Draw, crop and redact', icon: Icons.draw_rounded, module: 'UI', onTap: () => AppNav.openToolId('ui.annotate')),
              DfTile(title: 'Touch visualization', subtitle: 'Show taps / Pointer location settings', icon: Icons.touch_app_outlined, module: 'UI', onTap: () => showSettingsGuide(context, SettingsGuides.touch)),
              DfTile(title: 'Display testing', subtitle: 'Font size, display size, dark theme, orientation', icon: Icons.smartphone_rounded, module: 'UI', onTap: () => showDisplayGuides(context)),
            ]),
          ],
        );
      }),
    );
  }
}

/// UI-S02 launcher: permission status, initial tool, Start / capture / Stop with the real native state.
class _ToolboxCard extends GetView<InspectorHomeController> {
  const _ToolboxCard();

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final s = controller.support.value!;
      final ev = controller.state.value;
      final running = controller.running;
      final interrupted = ev.state == OverlayState.interrupted || ev.state == OverlayState.error;
      final busy = controller.busy.value;
      final tool = controller.tool.value;
      final (chip, tone) = running
          ? (CapabilityStatus.running.label, DfTone.success)
          : interrupted
              ? (CapabilityStatus.interrupted.label, DfTone.error)
              : (s.overlay.status.label, s.overlay.usable ? DfTone.info : DfTone.warning);
      return DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const DfIconBadge(Icons.layers_rounded, module: 'UI'),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text('Floating toolbox', style: context.tt.titleMedium),
                  InspectorChip(chip, tone: tone),
                ]),
              ),
            ]),
            const SizedBox(height: 8),
            Text(
              running
                  ? 'Running over other apps${ev.tool == null ? '' : ' · ${overlayToolLabel(ev.tool!)}'}${ev.state == OverlayState.minimized ? ' · minimized' : ''}. Open the app you want to inspect; use the bubble to switch tools.'
                  : 'A movable bubble with ruler, grid, colour picker, magnifier and reference overlay that works over any app.',
              style: context.tt.bodyMedium,
            ),
            if (ev.error != null && (running || interrupted)) ...[const SizedBox(height: 8), DfBanner(inspectorErrorText(ev.error), tone: DfTone.warning)],
            if (controller.message.value != null) ...[const SizedBox(height: 8), DfBanner(controller.message.value!, tone: DfTone.error)],
            const SizedBox(height: 12),
            _PermissionRow(
              title: 'Display over other apps',
              detail: s.overlay.usable ? 'Allowed' : (s.overlay.reason ?? 'Needed for every floating tool.'),
              ok: s.overlay.usable,
            ),
            _PermissionRow(
              title: 'Screen capture',
              detail: controller.captureActive
                  ? 'Allowed for this session'
                  : 'Only for colour picker and magnifier. Android asks each session; protected screens are never captured.',
              ok: controller.captureActive,
            ),
            if (!s.overlay.usable) ...[
              const SizedBox(height: 12),
              FilledButton.icon(onPressed: controller.requestOverlayPermission, icon: const Icon(Icons.open_in_new_rounded), label: const Text('Allow display over other apps')),
              const SizedBox(height: 4),
              Text('Find DevFriend in the list, turn the switch on, then come back. Ruler and grid need only this permission.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
            ] else if (!running) ...[
              const SizedBox(height: 12),
              Text('Start with', style: context.tt.titleSmall),
              const SizedBox(height: 6),
              DfChoiceChips<OverlayTool>(values: OverlayTool.values, selected: tool, label: overlayToolLabel, onSelected: controller.selectTool),
              if (overlayToolNeedsCapture(tool))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('${overlayToolLabel(tool)} needs screen capture: Android will ask you to allow it after the toolbox starts.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                ),
              if (tool == OverlayTool.reference)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                    OutlinedButton.icon(onPressed: busy ? null : controller.pickReference, icon: const Icon(Icons.image_search_rounded), label: Text(controller.referenceName.value == null ? 'Choose reference image' : 'Change reference')),
                    if (controller.referenceName.value != null) Text(controller.referenceName.value!, style: context.tt.bodySmall),
                  ]),
                ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: busy ? null : controller.start,
                icon: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow_rounded),
                label: const Text('Launch floating toolbox'),
              ),
            ] else ...[
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (!controller.captureActive)
                  OutlinedButton.icon(onPressed: busy ? null : controller.requestCapture, icon: const Icon(Icons.screenshot_monitor_rounded), label: const Text('Allow screen capture')),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: context.df.error, foregroundColor: context.cs.onError),
                  onPressed: busy ? null : controller.stop,
                  icon: const Icon(Icons.stop_rounded),
                  label: const Text('Stop toolbox'),
                ),
              ]),
            ],
          ],
        ),
      );
    });
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({required this.title, required this.detail, required this.ok});
  final String title;
  final String detail;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(ok ? Icons.check_circle_rounded : Icons.info_outline_rounded, size: 20, color: ok ? context.df.success : context.df.textMuted),
        const SizedBox(width: DfTokens.s8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
            Text(detail, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
          ]),
        ),
      ]),
    );
  }
}
