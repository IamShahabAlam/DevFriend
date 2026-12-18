import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../domain/platform/contracts/device_source.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import 'common.dart';

/// One system-settings shortcut with manual steps and how to restore the previous value (UI-10/UI-11).
class SettingsGuide {
  const SettingsGuide({required this.title, required this.summary, required this.target, required this.androidSteps, required this.iosSteps, required this.restore, this.iosNote});
  final String title;
  final String summary;
  final SettingsTarget target;
  final List<String> androidSteps;
  final List<String> iosSteps;
  final String restore;
  final String? iosNote;
}

class SettingsGuides {
  SettingsGuides._();

  static const touch = SettingsGuide(
    title: 'Show taps & pointer location',
    summary: 'Android can draw your touches on screen for recordings and demos. DevFriend opens the setting; it never records or tracks touches in other apps.',
    target: SettingsTarget.developer,
    androidSteps: [
      'If Developer options are hidden: Settings > About phone > tap "Build number" 7 times.',
      'Open Settings > System > Developer options.',
      'Scroll to "Input".',
      'Turn on "Show taps" (a dot for each touch) and/or "Pointer location" (coordinates bar and trails).',
    ],
    iosSteps: [
      'iOS has no system setting that shows taps over other apps.',
      'For demos, use a screen recording and describe the gestures, or use AssistiveTouch only as a visual aid.',
    ],
    restore: 'When you are done, return to Developer options and turn "Show taps" and "Pointer location" off. DevFriend cannot turn them off for you.',
    iosNote: 'Not available on iOS.',
  );

  static const fontSize = SettingsGuide(
    title: 'Font size',
    summary: 'Check layouts at large text sizes (spec target: 200%).',
    target: SettingsTarget.fontSize,
    androidSteps: ['Open Settings > Display > Display size and text (or "Font size").', 'Note the current position of the slider.', 'Move the "Font size" slider to the largest value and return to the app under test.'],
    iosSteps: ['Open Settings > Display & Brightness > Text Size and note the current value.', 'For the largest sizes: Settings > Accessibility > Display & Text Size > Larger Text.'],
    restore: 'Move the slider back to the value you noted (the default is the middle position on most devices).',
  );

  static const displaySize = SettingsGuide(
    title: 'Display size',
    summary: 'Changes the density (dp per pixel) to test crowded and roomy layouts.',
    target: SettingsTarget.display,
    androidSteps: ['Open Settings > Display > Display size and text (or "Display size").', 'Note the current step, then choose Smaller / Larger.'],
    iosSteps: ['Open Settings > Display & Brightness > Display Zoom (on supported iPhones).', 'Choose "Larger Text" or "Default"; the iPhone restarts the display.'],
    restore: 'Select the step you noted before (usually "Default").',
  );

  static const darkMode = SettingsGuide(
    title: 'Dark theme',
    summary: 'Verify light and dark appearance of the app under test.',
    target: SettingsTarget.display,
    androidSteps: ['Open Settings > Display > Dark theme (or use the Quick Settings "Dark theme" tile).', 'Toggle it and return to the app under test.'],
    iosSteps: ['Open Settings > Display & Brightness.', 'Choose Light or Dark (or use Control Centre > long-press brightness > Dark Mode).'],
    restore: 'Switch back to your previous theme (and re-enable "Automatic"/schedule if you used it).',
  );

  static const orientation = SettingsGuide(
    title: 'Orientation & rotation',
    summary: 'Test landscape layouts and rotation handling.',
    target: SettingsTarget.display,
    androidSteps: ['Swipe down twice for Quick Settings and turn "Auto-rotate" on (or Settings > Display > Auto-rotate screen).', 'Rotate the device in the app under test.'],
    iosSteps: ['Open Control Centre and turn off "Portrait Orientation Lock".', 'Rotate the device in the app under test.'],
    restore: 'Turn Auto-rotate / Orientation Lock back to the state it had before.',
  );

  static const display = [fontSize, displaySize, darkMode, orientation];
}

/// Opens a guide as a bottom sheet. "Open settings" uses [DeviceSource.openSettings]; when it returns
/// false or fails, the manual steps (always visible) are the fallback.
Future<void> showSettingsGuide(BuildContext context, SettingsGuide guide) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _GuideSheet(guide: guide),
  );
}

Future<void> showDisplayGuides(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.85),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text('Display testing', style: ctx.tt.titleLarge),
            const SizedBox(height: 4),
            Text('These are system settings: you change them manually and restore them afterwards.', style: ctx.tt.bodyMedium?.copyWith(color: ctx.df.textMuted)),
            const SizedBox(height: 12),
            DfListGroup(children: [
              for (final g in SettingsGuides.display)
                DfTile(
                  title: g.title,
                  subtitle: g.summary,
                  module: 'UI',
                  icon: switch (g.target) {
                    SettingsTarget.fontSize => Icons.text_fields_rounded,
                    _ when g == SettingsGuides.darkMode => Icons.dark_mode_outlined,
                    _ when g == SettingsGuides.orientation => Icons.screen_rotation_rounded,
                    _ => Icons.aspect_ratio_rounded,
                  },
                  onTap: () {
                    Navigator.pop(ctx);
                    showSettingsGuide(context, g);
                  },
                ),
            ]),
          ],
        ),
      ),
    ),
  );
}

class _GuideSheet extends StatelessWidget {
  const _GuideSheet({required this.guide});
  final SettingsGuide guide;

  bool get _ios => GetPlatform.isIOS;

  @override
  Widget build(BuildContext context) {
    return DfLocal<_GuideSheetController>(create: _GuideSheetController.new, builder: (c) => _sheet(context, c));
  }

  Widget _sheet(BuildContext context, _GuideSheetController c) {
    final g = guide;
    final steps = _ios ? g.iosSteps : g.androidSteps;
    final result = c.result;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(g.title, style: context.tt.titleLarge),
            const SizedBox(height: 6),
            Text(g.summary, style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
            const SizedBox(height: 8),
            const InspectorChip('Manual setting', tone: DfTone.info, icon: Icons.touch_app_outlined),
            if (_ios && g.iosNote != null) ...[const SizedBox(height: 8), DfBanner(g.iosNote!, tone: DfTone.warning)],
            if (result != null) ...[const SizedBox(height: 12), DfBanner(result, tone: c.failed ? DfTone.warning : DfTone.success)],
            const SizedBox(height: 12),
            Text('Steps', style: context.tt.titleSmall),
            const SizedBox(height: 6),
            for (var i = 0; i < steps.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 24, child: Text('${i + 1}.', style: context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w700))),
                  Expanded(child: Text(steps[i], style: context.tt.bodyMedium)),
                ]),
              ),
            const SizedBox(height: 4),
            DfBanner(g.restore, title: 'How to restore', tone: DfTone.info, icon: Icons.restore_rounded),
            const SizedBox(height: 16),
            if (!(_ios && g.iosNote != null))
              FilledButton.icon(
                onPressed: c.busy ? null : () => c.open(g.target),
                icon: c.busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.open_in_new_rounded),
                label: const Text('Open settings'),
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => DfFeedback.copy('${g.title}\n${[for (var i = 0; i < steps.length; i++) '${i + 1}. ${steps[i]}'].join('\n')}\nRestore: ${g.restore}', what: 'Steps'),
              icon: const Icon(Icons.copy_rounded),
              label: const Text('Copy steps'),
            ),
            const SizedBox(height: DfTokens.s8),
          ],
        ),
      ),
    );
  }
}

/// Local state of [_GuideSheet]: whether Open settings is running and what it reported.
class _GuideSheetController extends GetxController {
  String? result;
  bool failed = false;
  bool busy = false;

  Future<void> open(SettingsTarget target) async {
    busy = true;
    update();
    var ok = false;
    try {
      ok = await Get.find<DeviceSource>().openSettings(target);
    } catch (e) {
      Logger.logs('openSettings $target: $e');
      ok = false;
    }
    if (isClosed) return;
    busy = false;
    failed = !ok;
    result = ok ? 'Settings opened. Follow the steps below, then come back.' : 'This device did not open the settings screen automatically. Follow the steps below manually.';
    update();
  }
}
