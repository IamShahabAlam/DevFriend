import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/tool_registry.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import 'tool_widgets.dart';

/// APP-02 (browse): six modules and the complete tool catalog, filterable by module.
class ToolsView extends StatelessWidget {
  const ToolsView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfLocal<ToolsController>(create: ToolsController.new, builder: (c) => _build(c));
  }

  Widget _build(ToolsController c) {
    final selected = c.module;
    final modules = selected == null ? ToolRegistry.modules : [ToolRegistry.module(selected)];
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
                selected: selected,
                label: (id) => id == null ? 'All' : ToolRegistry.module(id).title,
                onSelected: c.select,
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

/// Local state of the Tools tab: the module filter (null = all).
class ToolsController extends GetxController {
  String? module;

  void select(String? id) {
    module = id;
    update();
  }
}
