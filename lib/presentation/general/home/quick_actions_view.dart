import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/tool_registry.dart';
import '../../../app/service/service_handler/tool_usage_store.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';

/// The tools picked for the Home quick actions, saved only when the user taps Save.
class QuickActionsController extends GetxController {
  static const max = ToolUsageStore.quickActionCount;

  final selected = <String>[].obs;

  @override
  void onInit() {
    super.onInit();
    selected.assignAll(ToolUsageStore.to.quickActions.value);
  }

  void reset() => selected.assignAll(ToolRegistry.defaultQuickActions);

  void toggle(String id, bool? on) {
    if (on == true && selected.length < max) {
      selected.add(id);
    } else if (on == false) {
      selected.remove(id);
    }
  }

  Future<void> save() async {
    await ToolUsageStore.to.setQuickActions(selected);
    Get.back();
  }
}

class QuickActionsBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(QuickActionsController());
  }
}

/// Customize the four Home quick actions.
class QuickActionsView extends GetView<QuickActionsController> {
  const QuickActionsView({super.key});

  @override
  Widget build(BuildContext context) {
    const max = QuickActionsController.max;
    return Obx(() {
      final selected = controller.selected;
      return DfPage(
        title: 'Quick actions',
        subtitle: 'Choose up to $max tools (${selected.length}/$max)',
        bottom: DfPrimaryBar(children: [
          OutlinedButton(onPressed: controller.reset, child: const Text('Reset')),
          FilledButton(onPressed: selected.isEmpty ? null : controller.save, child: const Text('Save')),
        ]),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final m in ToolRegistry.modules) ...[
              DfSectionHeader(m.title),
              DfListGroup(children: [
                for (final t in ToolRegistry.ofModule(m.id))
                  CheckboxListTile(
                    value: selected.contains(t.id),
                    title: Text(t.title),
                    subtitle: Text(t.subtitle),
                    secondary: DfIconBadge(t.icon, module: t.module),
                    onChanged: (v) => controller.toggle(t.id, v),
                  ),
              ]),
            ],
          ],
        ),
      );
    });
  }
}
