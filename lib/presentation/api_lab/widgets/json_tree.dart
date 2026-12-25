import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../domain/api_lab/json_tokens.dart';

/// Syntax colour of a JSON token, from the theme (light and dark).
Color? jsonColor(BuildContext context, JsonTokenKind k) => switch (k) {
      JsonTokenKind.key => context.df.info,
      JsonTokenKind.string => context.df.success,
      JsonTokenKind.number => context.df.warning,
      JsonTokenKind.boolean => context.df.module('DEV').fg,
      JsonTokenKind.nullValue => context.df.textMuted,
      JsonTokenKind.punctuation => null,
    };

/// Collapsible JSON tree. Children are built only when a node is expanded, so large documents stay cheap.
/// [filter] (lower-case) highlights keys/values containing it.
class JsonTree extends StatelessWidget {
  const JsonTree(this.data, {super.key, this.filter = ''});
  final dynamic data;
  final String filter;

  @override
  Widget build(BuildContext context) {
    return _JsonNode(name: r'$', value: data, depth: 0, filter: filter, initiallyOpen: true);
  }
}

class _JsonNode extends StatelessWidget {
  const _JsonNode({required this.name, required this.value, required this.depth, required this.filter, this.initiallyOpen = false});
  final String name;
  final dynamic value;
  final int depth;
  final String filter;
  final bool initiallyOpen;

  bool get _container => value is Map || value is List;

  String _summary() {
    final v = value;
    if (v is Map) return '{${v.length}}';
    if (v is List) return '[${v.length}]';
    if (v is String) return jsonEncode(v);
    return '$v';
  }

  @override
  Widget build(BuildContext context) => DfLocal<_JsonNodeController>(create: () => _JsonNodeController(initiallyOpen), builder: (c) => _node(context, c));

  Widget _node(BuildContext context, _JsonNodeController c) {
    final df = context.df;
    final hit = filter.isNotEmpty &&
        (name.toLowerCase().contains(filter) || (!_container && '$value'.toLowerCase().contains(filter)));
    final valueColor = switch (value) {
      String _ => jsonColor(context, JsonTokenKind.string),
      num _ => jsonColor(context, JsonTokenKind.number),
      bool _ => jsonColor(context, JsonTokenKind.boolean),
      null => jsonColor(context, JsonTokenKind.nullValue),
      _ => df.textMuted,
    };
    final label = Text.rich(
      TextSpan(children: [
        TextSpan(text: name, style: AppTheme.mono(context, color: jsonColor(context, JsonTokenKind.key))),
        TextSpan(text: ': ', style: AppTheme.mono(context)),
        TextSpan(text: _summary(), style: AppTheme.mono(context, color: valueColor)),
      ]),
    );
    final row = Container(
      color: hit ? df.warningBg : null,
      padding: EdgeInsets.only(left: 12.0 * depth.clamp(0, 8)),
      constraints: const BoxConstraints(minHeight: 32),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 32,
            child: _container
                ? Icon(c.open ? Icons.expand_more_rounded : Icons.chevron_right_rounded, size: 20, semanticLabel: c.open ? 'Collapse' : 'Expand')
                : null,
          ),
          Expanded(child: label),
        ],
      ),
    );
    if (!_container) return row;
    final entries = value is Map
        ? [for (final e in (value as Map).entries) MapEntry(e.key.toString(), e.value)]
        : [for (var i = 0; i < (value as List).length; i++) MapEntry('[$i]', (value as List)[i])];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(onTap: c.toggle, child: row),
        if (c.open) ...[
          for (final e in entries.take(c.shown)) _JsonNode(name: e.key, value: e.value, depth: depth + 1, filter: filter),
          if (entries.length > c.shown)
            Padding(
              padding: EdgeInsets.only(left: 12.0 * (depth + 1).clamp(0, 8)),
              child: TextButton(onPressed: c.showMore, child: Text('Show ${(entries.length - c.shown).clamp(0, _JsonNodeController.pageSize)} more of ${entries.length - c.shown}')),
            ),
        ],
      ],
    );
  }
}

/// Local state of one [_JsonNode]: whether it is expanded and how many children are shown.
class _JsonNodeController extends GetxController {
  _JsonNodeController(this.open);
  static const pageSize = 200;
  bool open;
  int shown = pageSize;

  void toggle() {
    open = !open;
    update();
  }

  void showMore() {
    shown += pageSize;
    update();
  }
}
