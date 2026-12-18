import 'package:flutter/material.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/jwt_tools.dart';
import '../../../domain/dev_toolkit/time_tools.dart';
import 'kit_widgets.dart';

/// KIT-10 date & timestamp converter: Unix seconds/milliseconds (explicit unit), ISO 8601, UTC/local
/// and any IANA zone, with offsets and DST gap/overlap reporting. Preferred zone and unit persist.
class TimeController extends GetxController {
  static const tool = 'time';

  final input = TextEditingController();
  final zoneText = TextEditingController();
  final zoneFocus = FocusNode();
  final unit = TimeInput.unixSeconds.obs;
  final zone = 'UTC'.obs;
  final deviceZone = RxnString();
  final result = Rxn<TimeConversion>();
  final error = RxnString();
  final hint = RxnString();
  late final List<String> zones;

  @override
  void onInit() {
    super.onInit();
    TimeTools.ensureInitialized();
    zones = TimeTools.allZones();
    _load();
  }

  Future<void> _load() async {
    final u = await KitPrefs.get<String>(tool, 'unit', TimeInput.unixSeconds.name);
    unit.value = TimeInput.values.firstWhere((e) => e.name == u, orElse: () => TimeInput.unixSeconds);
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      if (zones.contains(info.identifier)) deviceZone.value = info.identifier;
    } catch (e) {
      Logger.logs('TimeController: device zone unavailable: $e');
    }
    final z = await KitPrefs.get<String?>(tool, 'zone', null);
    setZone(z != null && (zones.contains(z) || z == 'UTC') ? z : (deviceZone.value ?? 'UTC'), persist: false);
  }

  void setUnit(TimeInput u) {
    unit.value = u;
    KitPrefs.set(tool, 'unit', u.name);
    hint.value = TimeTools.unitHint(u, input.text);
    result.value = null;
  }

  void setZone(String z, {bool persist = true}) {
    zone.value = z;
    zoneText.text = z;
    if (persist) KitPrefs.set(tool, 'zone', z);
    if (result.value != null) run();
  }

  void onInputChanged(String v) => hint.value = TimeTools.unitHint(unit.value, v);

  void now() {
    final n = DateTime.now().toUtc();
    input.text = switch (unit.value) {
      TimeInput.unixSeconds => '${n.millisecondsSinceEpoch ~/ 1000}',
      TimeInput.unixMillis => '${n.millisecondsSinceEpoch}',
      TimeInput.iso8601 => n.toIso8601String(),
    };
    hint.value = null;
    run();
  }

  void loadExample() {
    // 01:30 on 2026-11-01 happens twice in New York (clocks go back at 02:00): an ambiguous wall time.
    setUnit(TimeInput.iso8601);
    input.text = '2026-11-01T01:30:00';
    setZone('America/New_York');
    result.value = null;
    error.value = null;
  }

  void run() {
    error.value = null;
    result.value = null;
    try {
      result.value = TimeTools.convert(unit.value, input.text, zone.value, deviceZone: deviceZone.value);
    } on TimeError catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('TimeController.run: $e');
      error.value = 'This value could not be converted.';
    }
  }

  void reset() {
    input.clear();
    result.value = null;
    error.value = null;
    hint.value = null;
  }

  @override
  void onClose() {
    input.dispose();
    zoneText.dispose();
    zoneFocus.dispose();
    super.onClose();
  }
}

class TimeBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(TimeController.new);
}

class TimeView extends GetView<TimeController> {
  const TimeView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Date & timestamp converter',
      toolId: 'kit.time',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        FilledButton(onPressed: c.run, child: const Text('Convert')),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.schedule_rounded, text: 'Convert Unix timestamps and ISO 8601 dates between UTC, this device and any IANA time zone.'),
          DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Obx(() => KitField(
                      label: 'Input unit',
                      help: 'The unit is never guessed: seconds and milliseconds give very different dates.',
                      child: KitChoice<TimeInput>(values: TimeInput.values, selected: c.unit.value, label: (u) => u.label, onSelected: c.setUnit),
                    )),
                Obx(() => KitField(
                      label: 'Input',
                      child: TextField(
                        controller: c.input,
                        onChanged: c.onInputChanged,
                        keyboardType: c.unit.value == TimeInput.iso8601 ? TextInputType.datetime : const TextInputType.numberWithOptions(signed: true, decimal: true),
                        decoration: InputDecoration(
                          hintText: switch (c.unit.value) {
                            TimeInput.unixSeconds => '1797292800',
                            TimeInput.unixMillis => '1797292800000',
                            TimeInput.iso8601 => '2026-12-15T09:30:00Z',
                          },
                          helperText: c.hint.value,
                          helperMaxLines: 3,
                          helperStyle: TextStyle(color: context.df.warning),
                        ),
                        onSubmitted: (_) => c.run(),
                      ),
                    )),
                KitField(
                  label: 'Time zone',
                  help: 'Also used for ISO input without an offset (wall-clock time).',
                  child: RawAutocomplete<String>(
                    textEditingController: c.zoneText,
                    focusNode: c.zoneFocus,
                    optionsBuilder: (v) {
                      final q = v.text.trim().toLowerCase();
                      if (q.isEmpty || q == c.zone.value.toLowerCase()) return TimeTools.commonZones;
                      return c.zones.where((z) => z.toLowerCase().contains(q)).take(50);
                    },
                    onSelected: c.setZone,
                    fieldViewBuilder: (context, textCtrl, focus, onSubmit) => TextField(
                      controller: textCtrl,
                      focusNode: focus,
                      decoration: const InputDecoration(prefixIcon: Icon(Icons.public_rounded), hintText: 'e.g. Europe/London'),
                    ),
                    optionsViewBuilder: (context, onSelected, options) => Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 4,
                        borderRadius: BorderRadius.circular(DfTokens.rMedium),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 280, maxWidth: 360),
                          child: ListView(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            children: [for (final o in options) ListTile(title: Text(o), onTap: () => onSelected(o))],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Wrap(spacing: 8, children: [
                  TextButton.icon(onPressed: c.now, icon: const Icon(Icons.access_time_rounded, size: 18), label: const Text('Use current time')),
                  KitExampleButton(onPressed: c.loadExample, label: 'Load DST example'),
                  Obx(() => c.deviceZone.value == null
                      ? const SizedBox.shrink()
                      : TextButton(onPressed: () => c.setZone(c.deviceZone.value!), child: Text('Device zone (${c.deviceZone.value})'))),
                ]),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.error.value != null) return KitError(c.error.value!);
            final r = c.result.value;
            if (r == null) return const KitResultPlaceholder();
            final t = r.target;
            final rows = <(String, String)>[
              ('Unix seconds', '${r.seconds}'),
              ('Unix milliseconds', '${r.millis}'),
              ('ISO 8601 (UTC)', TimeTools.iso(TimeTools.view(r.utc, 'UTC'))),
              ('ISO 8601 (${t.zone})', TimeTools.iso(t)),
              ('Offset in ${t.zone}', '${TimeTools.offsetLabel(t.offset)} · ${t.abbreviation}${t.isDst ? ' · daylight saving' : ''}'),
              ('Weekday (${t.zone})', TimeTools.weekday(t.wall)),
              if (r.device != null) ('Device (${r.device!.zone})', '${TimeTools.iso(r.device!)} ${r.device!.abbreviation}'),
              ('HTTP date', TimeTools.httpDate(r.utc)),
              ('RFC 2822', TimeTools.rfc2822(t)),
              ('Relative', JwtTools.relative(r.utc, DateTime.now().toUtc())),
            ];
            final all = rows.map((e) => '${e.$1}: ${e.$2}').join('\n');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final n in r.notes) ...[
                  DfBanner(n, tone: n.startsWith('Ambiguous') ? DfTone.warning : DfTone.info),
                  const SizedBox(height: 8),
                ],
                KitResultCard(
                  status: t.isDst ? 'DST' : 'Standard time',
                  statusTone: DfTone.info,
                  onCopy: () => DfFeedback.copy(all, what: 'All formats'),
                  onShare: () => DfFeedback.shareText(all),
                  onReset: c.reset,
                  children: [
                    for (final (k, v) in rows) DfKeyValue(k, v, mono: true),
                    for (final alt in r.alternatives) ...[
                      const Divider(),
                      Text('Later occurrence of the same wall time', style: context.tt.titleSmall),
                      DfKeyValue('Unix seconds', '${alt.millisecondsSinceEpoch ~/ 1000}', mono: true),
                      DfKeyValue('ISO 8601 (${t.zone})', TimeTools.iso(TimeTools.view(alt, t.zone)), mono: true),
                    ],
                  ],
                ),
              ],
            );
          }),
        ],
      ),
    );
  }
}
