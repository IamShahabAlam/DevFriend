import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';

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

class _JsonNode extends StatefulWidget {
  const _JsonNode({required this.name, required this.value, required this.depth, required this.filter, this.initiallyOpen = false});
  final String name;
  final dynamic value;
  final int depth;
  final String filter;
  final bool initiallyOpen;

  @override
  State<_JsonNode> createState() => _JsonNodeState();
}

class _JsonNodeState extends State<_JsonNode> {
  late bool _open = widget.initiallyOpen;
  static const _pageSize = 200;
  int _shown = _pageSize;

  bool get _container => widget.value is Map || widget.value is List;

  String _summary() {
    final v = widget.value;
    if (v is Map) return '{${v.length}}';
    if (v is List) return '[${v.length}]';
    if (v is String) return jsonEncode(v);
    return '$v';
  }

  @override
  Widget build(BuildContext context) {
    final df = context.df;
    final hit = widget.filter.isNotEmpty &&
        (widget.name.toLowerCase().contains(widget.filter) || (!_container && '${widget.value}'.toLowerCase().contains(widget.filter)));
    final valueColor = switch (widget.value) {
      String _ => df.success,
      num _ => df.info,
      bool _ => df.warning,
      null => df.textMuted,
      _ => df.textMuted,
    };
    final label = Text.rich(
      TextSpan(children: [
        TextSpan(text: widget.name, style: AppTheme.mono(context).copyWith(fontWeight: FontWeight.w600)),
        TextSpan(text: ': ', style: AppTheme.mono(context)),
        TextSpan(text: _summary(), style: AppTheme.mono(context, color: valueColor)),
      ]),
    );
    final row = Container(
      color: hit ? df.warningBg : null,
      padding: EdgeInsets.only(left: 12.0 * widget.depth.clamp(0, 8)),
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 32,
            child: _container
                ? Icon(_open ? Icons.expand_more_rounded : Icons.chevron_right_rounded, size: 20, semanticLabel: _open ? 'Collapse' : 'Expand')
                : null,
          ),
          Expanded(child: label),
        ],
      ),
    );
    if (!_container) return row;
    final entries = widget.value is Map
        ? [for (final e in (widget.value as Map).entries) MapEntry(e.key.toString(), e.value)]
        : [for (var i = 0; i < (widget.value as List).length; i++) MapEntry('[$i]', (widget.value as List)[i])];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(onTap: () => setState(() => _open = !_open), child: row),
        if (_open) ...[
          for (final e in entries.take(_shown)) _JsonNode(name: e.key, value: e.value, depth: widget.depth + 1, filter: widget.filter),
          if (entries.length > _shown)
            Padding(
              padding: EdgeInsets.only(left: 12.0 * (widget.depth + 1).clamp(0, 8)),
              child: TextButton(onPressed: () => setState(() => _shown += _pageSize), child: Text('Show ${(entries.length - _shown).clamp(0, _pageSize)} more of ${entries.length - _shown}')),
            ),
        ],
      ],
    );
  }
}
