import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../app/service/service_handler/settings_store.dart';
import '../../../domain/platform/contracts/device_source.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../data/services/device_lab/hardware_results.dart';
import '../../../domain/device_lab/device_format.dart';

/// Icons for snapshot sections (view-side counterpart of SectionMeta).
IconData sectionIcon(String id) => switch (id) {
      'system' => Icons.smartphone_rounded,
      'storage' => Icons.storage_rounded,
      'memory' => Icons.memory_rounded,
      'battery' => Icons.battery_std_rounded,
      'cpu' => Icons.developer_board_rounded,
      'network' => Icons.wifi_rounded,
      'display' => Icons.screenshot_monitor_rounded,
      'identifiers' => Icons.key_rounded,
      'updates' => Icons.system_update_rounded,
      'developer' => Icons.developer_mode_rounded,
      _ => Icons.info_outline_rounded,
    };

/// Whether bytes are shown in binary units (Settings > units).
bool binaryBytes() => Get.isRegistered<SettingsStore>() && SettingsStore.to.storageUnit.value == 'binary';

/// One device value: label, value (selectable, copyable), source label and the reason when unknown.
class DeviceFieldTile extends StatelessWidget {
  const DeviceFieldTile(this.field, {super.key, this.binary = false});
  final DeviceField field;
  final bool binary;

  @override
  Widget build(BuildContext context) {
    final has = DeviceFormat.hasValue(field);
    final value = DeviceFormat.value(field, binaryBytes: binary);
    final tone = switch (field.source) {
      FieldSource.restricted => DfTone.warning,
      FieldSource.unavailable => DfTone.neutral,
      FieldSource.external => DfTone.info,
      _ => DfTone.neutral,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(field.label, style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
                const SizedBox(height: 2),
                SelectableText(
                  value,
                  style: has
                      ? (field.unit == null && value.length > 28 ? AppTheme.mono(context, size: 13) : context.tt.bodyLarge?.copyWith(fontWeight: FontWeight.w600))
                      : context.tt.bodyLarge?.copyWith(color: context.df.textMuted, fontStyle: FontStyle.italic),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FieldTag(DeviceFormat.sourceLabel(field.source), tone: tone),
                    if (field.sensitive) const FieldTag('Sensitive', tone: DfTone.warning, icon: Icons.visibility_off_outlined),
                  ],
                ),
                if (field.note != null) ...[
                  const SizedBox(height: 4),
                  Text(field.note!, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                ],
              ],
            ),
          ),
          if (has)
            IconButton(
              tooltip: 'Copy ${field.label}',
              icon: Icon(Icons.copy_rounded, size: 20, color: context.df.textMuted),
              onPressed: () => DfFeedback.copy(value, what: field.label),
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
  }
}

/// Source/sensitivity label of a value. Like DfStatusChip, but the text wraps instead of overflowing
/// in narrow tiles at large text scales (320 px, 200%).
class FieldTag extends StatelessWidget {
  const FieldTag(this.label, {super.key, this.tone = DfTone.neutral, this.icon});
  final String label;
  final DfTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.df;
    final (fg, bg) = switch (tone) {
      DfTone.neutral => (c.textMuted, c.surfaceMuted),
      DfTone.info => (c.info, c.infoBg),
      DfTone.success => (c.success, c.successBg),
      DfTone.warning => (c.warning, c.warningBg),
      DfTone.error => (c.error, c.errorBg),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
      child: Text.rich(
        TextSpan(children: [
          if (icon != null) ...[WidgetSpan(alignment: PlaceholderAlignment.middle, child: Icon(icon, size: 14, color: fg)), const TextSpan(text: ' ')],
          TextSpan(text: label),
        ]),
        style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// Runs [onTick] every [interval] only while this screen is the visible route and the app is in the
/// foreground (spec §8.2: no background polling). Cancelled on dispose.
class LiveScope extends StatelessWidget {
  const LiveScope({super.key, required this.onTick, required this.child, this.interval = const Duration(seconds: 2), this.enabled = true});
  final Future<void> Function() onTick;
  final Widget child;
  final Duration interval;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    // False when another screen is on top (or this one has left the tree).
    bool isCurrent() => context.mounted && (ModalRoute.of(context)?.isCurrent ?? true);
    return DfLocal<LiveScopeController>(
      create: () => LiveScopeController(onTick: onTick, interval: interval, enabled: enabled, isCurrent: isCurrent),
      didUpdate: (c) => c.sync(onTick: onTick, interval: interval, enabled: enabled, isCurrent: isCurrent),
      builder: (_) => child,
    );
  }
}

/// Timer and foreground tracking for one [LiveScope].
class LiveScopeController extends GetxController with WidgetsBindingObserver {
  LiveScopeController({required Future<void> Function() onTick, required Duration interval, required bool enabled, required bool Function() isCurrent})
      : _onTick = onTick,
        _interval = interval,
        _enabled = enabled,
        _isCurrent = isCurrent;

  Future<void> Function() _onTick;
  Duration _interval;
  bool _enabled;
  bool Function() _isCurrent;
  Timer? _timer;
  bool _busy = false;
  bool _foreground = true;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  /// Takes the parent's new values; restarts the timer when [enabled] or [interval] changed.
  void sync({required Future<void> Function() onTick, required Duration interval, required bool enabled, required bool Function() isCurrent}) {
    final restart = enabled != _enabled || interval != _interval;
    _onTick = onTick;
    _interval = interval;
    _enabled = enabled;
    _isCurrent = isCurrent;
    if (restart) {
      _stop();
      _start();
    }
  }

  void _start() {
    if (!_enabled || !_foreground) return;
    _timer ??= Timer.periodic(_interval, (_) => _tick());
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _tick() async {
    if (_busy || isClosed) return;
    if (!_isCurrent()) return; // another screen is on top
    _busy = true;
    try {
      await _onTick();
    } catch (_) {
      // Live sampling errors keep the last values; the screen's explicit Refresh reports errors.
    } finally {
      _busy = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _start();
      _tick();
    } else {
      _stop();
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.onClose();
  }
}

/// Step-by-step instructions (2-4 steps) when a settings screen cannot be opened directly.
class InstructionsSheet {
  InstructionsSheet._();

  static Future<void> show(BuildContext context, {required String title, required List<String> steps, String? intro, VoidCallback? onOpen, String openLabel = 'Open settings'}) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: c.tt.titleLarge),
              if (intro != null) ...[const SizedBox(height: 8), Text(intro, style: c.tt.bodyMedium?.copyWith(color: c.df.textMuted))],
              const SizedBox(height: 12),
              for (var i = 0; i < steps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(radius: 13, backgroundColor: c.df.module('DEV').bg, child: Text('${i + 1}', style: TextStyle(color: c.df.module('DEV').fg, fontSize: 13, fontWeight: FontWeight.w700))),
                      const SizedBox(width: 12),
                      Expanded(child: Text(steps[i], style: c.tt.bodyMedium)),
                    ],
                  ),
                ),
              if (onOpen != null) ...[
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.pop(c);
                    onOpen();
                  },
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: Text(openLabel),
                ),
              ],
              const SizedBox(height: 4),
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
            ],
          ),
        ),
      ),
    );
  }
}

/// Permission-denied state with retry and an open-settings path (hardware tests).
class PermissionDeniedCard extends StatelessWidget {
  const PermissionDeniedCard({super.key, required this.what, required this.onRetry, this.permanently = false});
  final String what;
  final VoidCallback onRetry;
  final bool permanently;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfBanner(
          permanently
              ? '$what access is blocked for DevFriend. Allow it in system settings, then come back and tap Try again.'
              : '$what access was not allowed. The test needs it only while it runs; nothing is recorded or uploaded.',
          title: '$what permission needed',
          tone: DfTone.warning,
          icon: Icons.lock_outline_rounded,
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonal(onPressed: onRetry, child: const Text('Try again')),
            OutlinedButton.icon(onPressed: openAppSettings, icon: const Icon(Icons.open_in_new_rounded, size: 18), label: const Text('Open settings')),
          ],
        ),
      ],
    );
  }
}

/// The user's manual verdict for a hardware test (never inferred automatically).
class ManualResultCard extends StatelessWidget {
  const ManualResultCard({super.key, required this.testId, required this.title, required this.question, this.passLabel = 'Works', this.failLabel = 'Problem found'});
  final String testId;
  final String title;
  final String question;
  final String passLabel;
  final String failLabel;

  @override
  Widget build(BuildContext context) {
    final store = HardwareResults.to;
    return DfCard(
      child: Obx(() {
        final r = store.results[testId];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Your result', style: context.tt.titleSmall),
            const SizedBox(height: 4),
            Text(question, style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  avatar: const Icon(Icons.check_rounded, size: 18),
                  label: Text(passLabel),
                  selected: r?.passed == true,
                  onSelected: (_) => store.record(testId, title, passed: true, label: passLabel),
                ),
                ChoiceChip(
                  avatar: const Icon(Icons.close_rounded, size: 18),
                  label: Text(failLabel),
                  selected: r?.passed == false,
                  onSelected: (_) => store.record(testId, title, passed: false, label: failLabel),
                ),
                if (r != null) TextButton(onPressed: () => store.clear(testId), child: const Text('Clear')),
              ],
            ),
            if (r != null) ...[
              const SizedBox(height: 6),
              Text('Recorded "${r.label}" for this session. It is included in the diagnostic report.', style: context.tt.bodySmall),
            ],
          ],
        );
      }),
    );
  }
}

/// Small card used on the overview (battery/storage/RAM/network).
class MetricCard extends StatelessWidget {
  const MetricCard({super.key, required this.icon, required this.label, required this.value, required this.caption, required this.source, this.onTap});
  final IconData icon;
  final String label;
  final String value;
  final String caption;
  final String source;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final a = context.df.module('DEV');
    return Material(
      color: context.df.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DfTokens.rLarge), side: BorderSide(color: context.df.border)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Semantics(
          button: onTap != null,
          label: '$label $value. $caption. Source $source',
          excludeSemantics: true,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(icon, size: 18, color: a.fg),
                  const SizedBox(width: 6),
                  Expanded(child: Text(label, style: context.tt.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis)),
                ]),
                const SizedBox(height: 6),
                Text(value, style: context.tt.titleLarge?.copyWith(fontWeight: FontWeight.w700), maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 2),
                Text(caption, style: context.tt.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text(source, style: context.tt.labelSmall?.copyWith(color: context.df.textMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
