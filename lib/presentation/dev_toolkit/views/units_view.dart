import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/rational.dart';
import '../../../domain/dev_toolkit/units.dart';
import 'kit_widgets.dart';

/// KIT-16 unit converter: storage (decimal and binary), length, speed, temperature and time, with
/// exact factors and the formula shown. The last category and unit pair persist.
class UnitsController extends GetxController {
  static const tool = 'units';

  final value = TextEditingController();
  final category = Units.storage.obs;
  final from = 'MB'.obs;
  final to = 'MiB'.obs;
  final result = RxnString();
  final exact = true.obs;
  final error = RxnString();

  @override
  void onInit() {
    super.onInit();
    _load();
  }

  Future<void> _load() async {
    final c = Units.category(await KitPrefs.get<String>(tool, 'category', 'storage'));
    category.value = c;
    from.value = c.unit(await KitPrefs.get<String>(tool, 'from.${c.id}', c.units[c.units.length > 2 ? 3 : 0].id)).id;
    to.value = c.unit(await KitPrefs.get<String>(tool, 'to.${c.id}', c.units[c.units.length > 7 ? 7 : 1].id)).id;
  }

  Future<void> setCategory(UnitCategory c) async {
    category.value = c;
    KitPrefs.set(tool, 'category', c.id);
    from.value = c.unit(await KitPrefs.get<String>(tool, 'from.${c.id}', c.units.first.id)).id;
    to.value = c.unit(await KitPrefs.get<String>(tool, 'to.${c.id}', c.units[1].id)).id;
    _maybeRun();
  }

  void setFrom(String id) {
    from.value = id;
    KitPrefs.set(tool, 'from.${category.value.id}', id);
    _maybeRun();
  }

  void setTo(String id) {
    to.value = id;
    KitPrefs.set(tool, 'to.${category.value.id}', id);
    _maybeRun();
  }

  void swap() {
    final f = from.value;
    setFrom(to.value);
    setTo(f);
  }

  void _maybeRun() {
    if (value.text.trim().isNotEmpty) run();
  }

  void loadExample() {
    setCategory(Units.storage).then((_) {
      setFrom('GB');
      setTo('GiB');
      value.text = '500';
      run();
    });
  }

  void run() {
    error.value = null;
    result.value = null;
    final v = Rational.tryParse(value.text);
    if (value.text.trim().isEmpty) {
      error.value = 'Enter a value to convert.';
      return;
    }
    if (v == null) {
      error.value = '"${value.text.trim()}" is not a number. Use "." for decimals.';
      return;
    }
    try {
      final r = Units.convert(category.value, from.value, to.value, v);
      exact.value = r.isExactAt(10);
      result.value = r.toTrimmedString(10);
    } on ArgumentError catch (e) {
      error.value = '${e.message}';
    }
  }

  void reset() {
    value.clear();
    result.value = null;
    error.value = null;
  }

  @override
  void onClose() {
    value.dispose();
    super.onClose();
  }
}

class UnitsBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(UnitsController.new);
}

class UnitsView extends GetView<UnitsController> {
  const UnitsView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Unit converter',
      toolId: 'kit.units',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        FilledButton(onPressed: c.run, child: const Text('Convert units')),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.swap_horiz_rounded, text: 'Exact conversions with international definitions. Decimal (kB, MB) and binary (KiB, MiB) storage units are labelled separately.'),
          DfCard(
            child: Obx(() {
              final cat = c.category.value;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  KitField(label: 'Category', child: KitChoice<UnitCategory>(values: Units.categories, selected: cat, label: (x) => x.label, onSelected: c.setCategory)),
                  KitField(label: 'Value', child: TextField(controller: c.value, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true), onSubmitted: (_) => c.run())),
                  KitField(
                    label: 'From',
                    child: KitDropdown<String>(key: ValueKey('from.${cat.id}'), values: cat.units.map((u) => u.id).toList(), value: c.from.value, label: (id) => cat.unit(id).label, onChanged: c.setFrom, semanticLabel: 'From unit'),
                  ),
                  Align(alignment: Alignment.center, child: IconButton(tooltip: 'Swap units', icon: const Icon(Icons.swap_vert_rounded), onPressed: c.swap)),
                  KitField(
                    label: 'To',
                    child: KitDropdown<String>(key: ValueKey('to.${cat.id}'), values: cat.units.map((u) => u.id).toList(), value: c.to.value, label: (id) => cat.unit(id).label, onChanged: c.setTo, semanticLabel: 'To unit'),
                  ),
                  KitExampleButton(onPressed: c.loadExample),
                ],
              );
            }),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.error.value != null) return KitError(c.error.value!);
            final r = c.result.value;
            if (r == null) return const KitResultPlaceholder();
            final cat = c.category.value;
            final line = '${c.value.text.trim()} ${c.from.value} = $r ${c.to.value}';
            return KitResultCard(
              status: c.exact.value ? 'Exact' : 'Rounded to 10 decimals',
              statusTone: c.exact.value ? DfTone.success : DfTone.info,
              onCopy: () => DfFeedback.copy(r, what: 'Result'),
              onShare: () => DfFeedback.shareText(line),
              onReset: c.reset,
              children: [
                SelectableText('${Rational.group(r)} ${c.to.value}', style: context.tt.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(line, style: context.tt.bodyMedium),
                const SizedBox(height: 8),
                Text('Formula: ${Units.formula(cat, c.from.value, c.to.value)}', style: context.tt.bodySmall),
              ],
            );
          }),
        ],
      ),
    );
  }
}
