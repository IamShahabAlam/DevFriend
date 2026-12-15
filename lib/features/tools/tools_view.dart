import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../app/registry/tool_registry.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/df_components.dart';
import 'tool_widgets.dart';

/// APP-02 (browse): six modules and the complete tool catalog, filterable by module.
class ToolsView extends StatefulWidget {
  const ToolsView({super.key});

  @override
  State<ToolsView> createState() => _ToolsViewState();
}

class _ToolsViewState extends State<ToolsView> {
  String? _module; // null = all

  @override
  Widget build(BuildContext context) {
    final modules = _module == null ? ToolRegistry.modules : [ToolRegistry.module(_module!)];
    return Scaffold(
      appBar: AppBar(title: const Text('Tools')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              const SearchEntryField(hint: 'Search all tools'),
              const SizedBox(height: 12),
              DfChoiceChips<String?>(
                values: [null, ...ToolRegistry.modules.map((m) => m.id)],
                selected: _module,
                label: (id) => id == null ? 'All' : ToolRegistry.module(id).title,
                onSelected: (id) => setState(() => _module = id),
              ),
              for (final m in modules) ...[
                DfSectionHeader(m.title, action: 'Open', onAction: () => Get.toNamed(m.route)),
                DfListGroup(children: [for (final t in ToolRegistry.ofModule(m.id)) ToolTile(tool: t)]),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
