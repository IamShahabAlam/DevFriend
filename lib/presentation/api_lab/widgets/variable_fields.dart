import 'package:flutter/material.dart';

import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../domain/api_lab/json_tokens.dart';
import '../../../domain/api_lab/variable_suggest.dart';
import '../../../domain/api_lab/variables.dart';

/// Style of a search match: background, weight and underline, so it does not depend on colour alone.
TextStyle matchStyle(BuildContext context) =>
    TextStyle(backgroundColor: context.df.warningBg, color: context.df.warning, fontWeight: FontWeight.w700, decoration: TextDecoration.underline, decorationColor: context.df.warning);

/// [text] with every occurrence of [terms] marked.
TextSpan highlightSpan(BuildContext context, String text, Iterable<String> terms, {TextStyle? style}) {
  final ranges = matchRanges(text, terms);
  if (ranges.isEmpty) return TextSpan(text: text, style: style);
  final spans = <TextSpan>[];
  var last = 0;
  for (final (a, b) in ranges) {
    if (a > last) spans.add(TextSpan(text: text.substring(last, a)));
    spans.add(TextSpan(text: text.substring(a, b), style: matchStyle(context)));
    last = b;
  }
  if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
  return TextSpan(style: style, children: spans);
}

/// Search terms of a query, as used by the request search.
List<String> searchTerms(String query) => query.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();

/// Variables offered while a `{{reference}}` is being typed in [field]. Takes no space otherwise.
class VarSuggestions extends StatelessWidget {
  const VarSuggestions({super.key, required this.field, required this.vars, required this.onChanged, this.onCreate});
  final TextEditingController field;

  /// Scopes that apply to the request (null = unknown yet, nothing is offered).
  final ResolutionContext? vars;

  /// Called with the new text after a suggestion was inserted.
  final ValueChanged<String> onChanged;

  /// Offers to create a variable that does not exist.
  final ValueChanged<String>? onCreate;

  void _insert(OpenReference ref, String name) {
    final (text, cursor) = completeReference(field.text, ref, name);
    field.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: cursor));
    onChanged(text);
  }

  @override
  Widget build(BuildContext context) {
    final scopes = vars;
    if (scopes == null) return const SizedBox.shrink();
    // A tap here counts as a tap on the field, so the keyboard stays open.
    return TextFieldTapRegion(
      child: ListenableBuilder(
        listenable: field,
        builder: (context, _) {
          final sel = field.selection;
          final ref = sel.isValid && sel.isCollapsed ? openReferenceAt(field.text, sel.baseOffset) : null;
          if (ref == null) return const SizedBox.shrink();
          final hits = suggestVariables(scopes, ref.query);
          final typed = ref.query.trim();
          // Nothing matches what is typed: offer names that look like it (a typo or different case).
          final near = <VarSuggestion>[];
          if (hits.isEmpty && typed.isNotEmpty) {
            final all = {for (final v in suggestVariables(scopes, '', limit: 1000)) v.name: v};
            near.addAll([for (final n in similarNames(typed, all.keys)) ?all[n]]);
          }
          // The cursor is inside a complete reference to an existing variable: nothing to suggest.
          final whole = field.text.substring(ref.start, ref.end);
          if (whole.endsWith('}}') && hits.any((h) => '{{${h.name}}}' == whole)) return const SizedBox.shrink();
          return Container(
            key: const ValueKey('api-var-suggestions'),
            margin: const EdgeInsets.only(top: 4),
            constraints: const BoxConstraints(maxHeight: 220),
            decoration: BoxDecoration(color: context.df.surface, border: Border.all(color: context.cs.primary), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
            clipBehavior: Clip.antiAlias,
            child: Material(
              type: MaterialType.transparency,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hits.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                        child: Text(near.isEmpty ? 'No variable matches “$typed”' : 'No variable matches “$typed”. Did you mean:', style: context.tt.bodySmall?.copyWith(color: context.df.error)),
                      ),
                    for (final h in [...hits, ...near]) _row(context, ref, h, typed),
                    if (onCreate != null && typed.isNotEmpty && !hits.any((h) => h.name == typed) && !typed.startsWith(r'$'))
                      InkWell(
                        key: const ValueKey('api-var-create'),
                        onTap: () {
                          _insert(ref, typed);
                          onCreate!(typed);
                        },
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          child: Row(children: [
                            Icon(Icons.add_rounded, size: 18, color: context.cs.primary),
                            const SizedBox(width: 6),
                            Expanded(child: Text('Create “$typed”', style: context.tt.bodyMedium?.copyWith(color: context.cs.primary, fontWeight: FontWeight.w600))),
                          ]),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _row(BuildContext context, OpenReference ref, VarSuggestion h, String typed) {
    final detail = h.secret && h.usable ? '••••••' : (h.usable ? h.preview : varStatusLabel(h.status));
    return InkWell(
      key: ValueKey('api-var-${h.name}'),
      onTap: () => _insert(ref, h.name),
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Flexible(flex: 3, child: Text.rich(highlightSpan(context, h.name, [typed], style: AppTheme.mono(context).copyWith(fontWeight: FontWeight.w600)), maxLines: 1, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            Expanded(flex: 4, child: Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.bodySmall?.copyWith(color: h.usable ? null : context.df.error))),
            const SizedBox(width: 8),
            Flexible(flex: 2, child: Text(h.scope == null ? 'Dynamic' : varScopeLabel(h.scope!), maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.labelSmall?.copyWith(color: context.df.textMuted))),
          ],
        ),
      ),
    );
  }
}
