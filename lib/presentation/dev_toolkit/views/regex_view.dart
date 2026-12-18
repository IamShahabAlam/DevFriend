import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/regex_tools.dart';
import 'kit_widgets.dart';

/// KIT-09 regex tester (Dart RegExp = ECMAScript syntax). Evaluation runs in a killable isolate with
/// a time limit and output caps. Only the flags persist; pattern and text stay in memory.
class RegexController extends GetxController {
  static const tool = 'regex';

  final pattern = TextEditingController();
  final text = TextEditingController();
  final replacement = TextEditingController();
  final flags = const RegexFlags().obs;
  final useReplace = false.obs;
  final timeoutSeconds = 2.obs;
  final running = false.obs;
  final result = Rxn<RegexRunResult>();
  final error = RxnString();
  final errorTitle = RxnString();
  String _testedText = '';
  RegexJob? _job;

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<String>(tool, 'flags', 'g').then((f) => flags.value = RegexFlags.fromLetters(f));
  }

  void setFlags(RegexFlags f) {
    flags.value = f;
    KitPrefs.set(tool, 'flags', f.letters);
  }

  void loadExample() {
    pattern.text = r'(?<user>[\w.+-]+)@(?<domain>[\w-]+\.[\w.]+)';
    text.text = 'Contact ada@example.test or grace.h@example.org.\nNot an address: dev@localhost';
    replacement.text = r'$<user> [at] $<domain>';
    useReplace.value = true;
    _clear();
  }

  void loadSlowExample() {
    // Classic catastrophic backtracking: shows the time limit and Cancel working.
    pattern.text = r'^(a+)+$';
    text.text = '${'a' * 32}!';
    useReplace.value = false;
    _clear();
  }

  void _clear() {
    result.value = null;
    error.value = null;
    errorTitle.value = null;
  }

  Future<void> run() async {
    _clear();
    if (pattern.text.isEmpty) {
      error.value = 'Enter a regular expression.';
      return;
    }
    if (text.text.length > RegexTools.maxInputChars) {
      error.value = 'The test text is limited to ${RegexTools.maxInputChars ~/ 1000}k characters.';
      return;
    }
    running.value = true;
    _testedText = text.text;
    try {
      _job = await RegexJob.start(pattern.text, flags.value, text.text, replacement: useReplace.value ? replacement.text : null, timeout: Duration(seconds: timeoutSeconds.value));
      final r = await _job!.result;
      if (r.syntaxError != null) {
        errorTitle.value = 'Invalid pattern';
        error.value = r.syntaxError;
      } else {
        result.value = r;
      }
    } on RegexTimeout catch (e) {
      errorTitle.value = 'Stopped: time limit reached';
      error.value = 'The expression ran longer than ${e.timeout.inSeconds} s and was stopped. This usually means catastrophic backtracking (nested quantifiers like (a+)+). Simplify the pattern or shorten the text.';
    } on RegexCancelled {
      errorTitle.value = 'Cancelled';
      error.value = 'The evaluation was cancelled.';
    } catch (e) {
      Logger.logs('RegexController.run: $e');
      error.value = 'The expression could not be evaluated.';
    } finally {
      _job = null;
      running.value = false;
    }
  }

  void cancel() => _job?.cancel();

  void reset() {
    cancel();
    pattern.clear();
    text.clear();
    replacement.clear();
    _clear();
  }

  String get testedText => _testedText;

  @override
  void onClose() {
    _job?.cancel();
    pattern.dispose();
    text.dispose();
    replacement.dispose();
    super.onClose();
  }
}

class RegexBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(RegexController.new);
}

class RegexView extends GetView<RegexController> {
  const RegexView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Regex tester',
      toolId: 'kit.regex',
      bottom: DfPrimaryBar(children: [
        Obx(() => c.running.value ? OutlinedButton(onPressed: c.cancel, child: const Text('Cancel')) : OutlinedButton(onPressed: c.reset, child: const Text('Reset'))),
        Obx(() => FilledButton(onPressed: c.running.value ? null : c.run, child: Text(c.running.value ? 'Running…' : 'Test expression'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.manage_search_rounded, text: 'Dart/ECMAScript regular expressions with flags, groups and a replace preview. Runs in the background with a time limit.'),
          DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KitField(
                  label: 'Expression',
                  child: TextField(controller: c.pattern, style: AppTheme.mono(context), decoration: const InputDecoration(hintText: r'\b[A-Z][a-z]+\b', prefixText: '/ ', suffixText: ' /')),
                ),
                KitField(
                  label: 'Flags',
                  child: Obx(() {
                    final f = c.flags.value;
                    Widget chip(String label, String tip, bool v, RegexFlags Function(bool) next) => Tooltip(
                          message: tip,
                          child: FilterChip(label: Text(label), selected: v, onSelected: (s) => c.setFlags(next(s))),
                        );
                    return Wrap(spacing: 8, runSpacing: 8, children: [
                      chip('g global', 'Find all matches', f.global, (v) => f.copyWith(global: v)),
                      chip('i ignore case', 'Case-insensitive', f.caseInsensitive, (v) => f.copyWith(caseInsensitive: v)),
                      chip('m multiline', '^ and \$ match at line breaks', f.multiLine, (v) => f.copyWith(multiLine: v)),
                      chip('s dotAll', '. also matches line breaks', f.dotAll, (v) => f.copyWith(dotAll: v)),
                      chip('u unicode', 'Unicode mode', f.unicode, (v) => f.copyWith(unicode: v)),
                    ]);
                  }),
                ),
                DfTextArea(controller: c.text, label: 'Test string', minLines: 3, maxLines: 10),
                Obx(() => KitSwitch(title: 'Replace preview', subtitle: r'Use $1, $<name>, $& and $$ in the replacement.', value: c.useReplace.value, onChanged: (v) => c.useReplace.value = v)),
                Obx(() => c.useReplace.value
                    ? KitField(label: 'Replace with', child: TextField(controller: c.replacement, style: AppTheme.mono(context)))
                    : const SizedBox.shrink()),
                Obx(() => KitField(
                      label: 'Time limit',
                      child: KitChoice<int>(values: const [1, 2, 5], selected: c.timeoutSeconds.value, label: (v) => '$v s', onSelected: (v) => c.timeoutSeconds.value = v),
                    )),
                Wrap(spacing: 8, children: [
                  KitExampleButton(onPressed: c.loadExample),
                  KitExampleButton(onPressed: c.loadSlowExample, label: 'Load slow example'),
                ]),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.running.value) return KitProgress(label: 'Evaluating in the background…', onCancel: c.cancel);
            if (c.error.value != null) return KitError(c.error.value!, title: c.errorTitle.value);
            final r = c.result.value;
            if (r == null) return const KitResultPlaceholder();
            return _RegexResult(result: r, text: c.testedText, onReset: c.reset);
          }),
        ],
      ),
    );
  }
}

class _RegexResult extends StatelessWidget {
  const _RegexResult({required this.result, required this.text, required this.onReset});
  final RegexRunResult result;
  final String text;
  final VoidCallback onReset;

  static const _previewChars = 20000;
  static const _listed = 200;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final mono = AppTheme.mono(context);
    final spans = <TextSpan>[];
    final shown = text.length > _previewChars ? text.substring(0, _previewChars) : text;
    var last = 0;
    for (final m in r.matches) {
      if (m.start >= shown.length) break;
      if (m.start < last) continue;
      spans.add(TextSpan(text: shown.substring(last, m.start)));
      final end = m.end.clamp(m.start, shown.length);
      spans.add(TextSpan(
        text: m.start == end ? '⌶' : shown.substring(m.start, end),
        style: TextStyle(backgroundColor: context.df.warningBg, color: context.df.warning, fontWeight: FontWeight.w700),
      ));
      last = end;
    }
    spans.add(TextSpan(text: shown.substring(last)));
    final count = '${r.totalMatches}${r.truncatedMatches ? '+' : ''} ${r.totalMatches == 1 ? 'match' : 'matches'}';
    final matchList = r.matches.map((m) => '[${m.start}-${m.end}] ${m.text}${m.groups.isEmpty ? '' : '  ${m.groups.map((g) => '${g.name}=${g.value ?? '∅'}').join(', ')}'}').join('\n');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KitResultCard(
          title: count,
          status: '${r.elapsedMs} ms',
          statusTone: r.totalMatches == 0 ? DfTone.neutral : DfTone.success,
          onCopy: r.matches.isEmpty ? null : () => DfFeedback.copy(matchList, what: 'Matches'),
          onReset: onReset,
          children: [
            if (r.truncatedMatches) ...[DfBanner('Only the first ${RegexTools.maxMatches} matches are collected.', tone: DfTone.warning), const SizedBox(height: 8)],
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: context.df.surfaceMuted, borderRadius: BorderRadius.circular(DfTokens.rMedium)),
              child: SelectableText.rich(TextSpan(style: mono, children: spans)),
            ),
            if (text.length > _previewChars) Padding(padding: const EdgeInsets.only(top: 6), child: Text('Highlighting shows the first ${_previewChars ~/ 1000}k characters.', style: context.tt.bodySmall)),
            for (final (i, m) in r.matches.take(_listed).indexed) ...[
              const Divider(),
              Text('Match ${i + 1} · index ${m.start}–${m.end}', style: context.tt.labelLarge),
              SelectableText(m.text.isEmpty ? '(empty match)' : m.text, style: mono),
              for (final g in m.groups) Text('  ${int.tryParse(g.name) != null ? 'Group ${g.name}' : g.name}: ${g.value ?? '(did not participate)'}', style: mono.copyWith(color: context.df.textMuted)),
            ],
            if (r.matches.length > _listed) Padding(padding: const EdgeInsets.only(top: 8), child: Text('${r.matches.length - _listed} more matches not listed. Copy includes all collected matches.', style: context.tt.bodySmall)),
          ],
        ),
        if (r.replaced != null) ...[
          const SizedBox(height: 12),
          KitResultCard(
            title: 'Replace preview',
            status: r.replacedTruncated ? 'Truncated' : null,
            statusTone: DfTone.warning,
            onCopy: () => DfFeedback.copy(r.replaced!, what: 'Replaced text'),
            onShare: () => DfFeedback.shareText(r.replaced!),
            children: [KitOutputText(r.replaced!)],
          ),
        ],
      ],
    );
  }
}
