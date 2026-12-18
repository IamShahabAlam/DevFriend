import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/calc_tools.dart';
import '../../../domain/dev_toolkit/rational.dart';
import 'kit_widgets.dart';

/// KIT-15 tax, discount and percentage calculators with exact decimal arithmetic and an explicit
/// rounding mode (default: 2 decimals, half up). Operation, rate, decimals and rounding persist.
class CalcController extends GetxController {
  static const tool = 'calc';

  final first = TextEditingController();
  final second = TextEditingController();
  final op = CalcOperation.addTax.obs;
  final decimals = 2.obs;
  final rounding = RoundingMode.halfUp.obs;
  final result = Rxn<CalcResult>();
  final error = RxnString();

  @override
  void onInit() {
    super.onInit();
    _load();
  }

  Future<void> _load() async {
    final o = await KitPrefs.get<String>(tool, 'op', CalcOperation.addTax.name);
    op.value = CalcOperation.values.firstWhere((e) => e.name == o, orElse: () => CalcOperation.addTax);
    decimals.value = await KitPrefs.get<int>(tool, 'decimals', 2);
    final r = await KitPrefs.get<String>(tool, 'rounding', RoundingMode.halfUp.name);
    rounding.value = RoundingMode.values.firstWhere((e) => e.name == r, orElse: () => RoundingMode.halfUp);
    // A tax/discount rate is a useful, non-sensitive value to keep.
    if (_rateOp(op.value)) second.text = await KitPrefs.get<String>(tool, 'rate.${op.value.name}', '');
  }

  bool _rateOp(CalcOperation o) => o == CalcOperation.addTax || o == CalcOperation.extractTax || o == CalcOperation.discount;

  Future<void> setOp(CalcOperation o) async {
    op.value = o;
    KitPrefs.set(tool, 'op', o.name);
    result.value = null;
    error.value = null;
    second.text = _rateOp(o) ? await KitPrefs.get<String>(tool, 'rate.${o.name}', '') : '';
  }

  void setDecimals(int d) {
    decimals.value = d;
    KitPrefs.set(tool, 'decimals', d);
    if (result.value != null) run();
  }

  void setRounding(RoundingMode m) {
    rounding.value = m;
    KitPrefs.set(tool, 'rounding', m.name);
    if (result.value != null) run();
  }

  void loadExample() {
    final (a, b) = switch (op.value) {
      CalcOperation.addTax => ('1000', '15'),
      CalcOperation.extractTax => ('1150', '15'),
      CalcOperation.discount => ('249.99', '20'),
      CalcOperation.discountRate => ('80', '60'),
      CalcOperation.percentChange => ('120', '150'),
      CalcOperation.percentOf => ('640', '12.5'),
      CalcOperation.ratio => ('45', '180'),
    };
    first.text = a;
    second.text = b;
    result.value = null;
    error.value = null;
  }

  void run() {
    error.value = null;
    result.value = null;
    try {
      result.value = Calculator.run(op.value, first.text, second.text, decimals: decimals.value, mode: rounding.value);
      if (_rateOp(op.value)) KitPrefs.set(tool, 'rate.${op.value.name}', second.text.trim());
    } on CalcError catch (e) {
      error.value = e.message;
    }
  }

  void reset() {
    first.clear();
    second.clear();
    result.value = null;
    error.value = null;
  }

  @override
  void onClose() {
    first.dispose();
    second.dispose();
    super.onClose();
  }
}

class CalcBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(CalcController.new);
}

class CalcView extends GetView<CalcController> {
  const CalcView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    const numKb = TextInputType.numberWithOptions(decimal: true, signed: true);
    return DfPage(
      title: 'Tax, discount & percentage',
      toolId: 'kit.calc',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        FilledButton(onPressed: c.run, child: const Text('Calculate')),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.percent_rounded, text: 'Exact decimal math (no floating-point rounding errors). Currency-independent.'),
          DfCard(
            child: Obx(() => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    KitField(
                      label: 'Calculation',
                      child: KitDropdown<CalcOperation>(values: CalcOperation.values, value: c.op.value, label: (o) => o.label, onChanged: c.setOp, semanticLabel: 'Calculation'),
                    ),
                    KitField(label: c.op.value.firstLabel, child: TextField(key: const ValueKey('calc.first'), controller: c.first, keyboardType: numKb, decoration: const InputDecoration(hintText: '0.00'))),
                    KitField(
                      label: c.op.value.secondLabel,
                      child: TextField(key: const ValueKey('calc.second'), controller: c.second, keyboardType: numKb, decoration: const InputDecoration(hintText: '0'), onSubmitted: (_) => c.run()),
                    ),
                    KitField(label: 'Decimals', child: KitChoice<int>(values: const [0, 2, 3, 4], selected: c.decimals.value, label: (d) => '$d', onSelected: c.setDecimals)),
                    KitField(
                      label: 'Rounding',
                      child: KitDropdown<RoundingMode>(values: RoundingMode.values, value: c.rounding.value, label: (m) => m.label, onChanged: c.setRounding, semanticLabel: 'Rounding mode'),
                    ),
                    KitExampleButton(onPressed: c.loadExample),
                    Text('Use "." for decimals. Thousands separators like 1,250.50 are accepted.', style: context.tt.bodySmall),
                  ],
                )),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.error.value != null) return KitError(c.error.value!);
            final r = c.result.value;
            if (r == null) return const KitResultPlaceholder();
            final text = r.asText();
            return KitResultCard(
              title: c.op.value.label,
              status: '${c.decimals.value} dp · ${c.rounding.value.label}',
              statusTone: DfTone.info,
              onCopy: () => DfFeedback.copy(text, what: 'Result'),
              onShare: () => DfFeedback.shareText(text),
              onReset: c.reset,
              children: [
                for (final l in r.lines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      children: [
                        Text(l.label, style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
                        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, children: [
                          SelectableText('${Rational.group(l.value)}${l.suffix}', style: (l.primary ? context.tt.headlineSmall : context.tt.titleMedium)?.copyWith(fontWeight: FontWeight.w700)),
                          if (!l.exact) Text('rounded', style: context.tt.labelSmall),
                        ]),
                      ],
                    ),
                  ),
                if (r.note != null) ...[const SizedBox(height: 8), DfBanner(r.note!, tone: DfTone.warning)],
                const SizedBox(height: 8),
                Text(r.formula, style: context.tt.bodySmall),
              ],
            );
          }),
        ],
      ),
    );
  }
}
