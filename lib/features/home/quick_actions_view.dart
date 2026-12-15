import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../app/registry/tool_registry.dart';
import '../../app/stores/tool_usage_store.dart';
import '../../core/widgets/df_components.dart';
import '../../core/widgets/df_page.dart';

/// Customize the four Home quick actions.
class QuickActionsView extends StatefulWidget {
  const QuickActionsView({super.key});

  @override
  State<QuickActionsView> createState() => _QuickActionsViewState();
}

class _QuickActionsViewState extends State<QuickActionsView> {
  late final List<String> _selected = [...ToolUsageStore.to.quickActions.value];

  @override
  Widget build(BuildContext context) {
    const max = ToolUsageStore.quickActionCount;
    return DfPage(
      title: 'Quick actions',
      subtitle: 'Choose up to $max tools (${_selected.length}/$max)',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: () => setState(() => _selected..clear()..addAll(ToolRegistry.defaultQuickActions)), child: const Text('Reset')),
        FilledButton(
          onPressed: _selected.isEmpty
              ? null
              : () async {
                  await ToolUsageStore.to.setQuickActions(_selected);
                  Get.back();
                },
          child: const Text('Save'),
        ),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final m in ToolRegistry.modules) ...[
            DfSectionHeader(m.title),
            DfListGroup(children: [
              for (final t in ToolRegistry.ofModule(m.id))
                CheckboxListTile(
                  value: _selected.contains(t.id),
                  title: Text(t.title),
                  subtitle: Text(t.subtitle),
                  secondary: DfIconBadge(t.icon, module: t.module),
                  onChanged: (v) => setState(() {
                    if (v == true && _selected.length < max) {
                      _selected.add(t.id);
                    } else if (v == false) {
                      _selected.remove(t.id);
                    }
                  }),
                ),
            ]),
          ],
        ],
      ),
    );
  }
}
