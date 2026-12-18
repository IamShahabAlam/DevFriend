import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/navigation.dart';
import '../../../app/config/tool_registry.dart';
import '../../../routes/app_pages.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';

/// Tappable search field that opens the full search page (APP-02).
class SearchEntryField extends StatelessWidget {
  const SearchEntryField({super.key, this.hint = 'What do you want to do?'});
  final String hint;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Search tools',
      child: Material(
        color: context.df.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DfTokens.rLarge), side: BorderSide(color: context.df.border)),
        child: InkWell(
          borderRadius: BorderRadius.circular(DfTokens.rLarge),
          onTap: () => Get.toNamed(PageNames.search),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Icon(Icons.search_rounded, color: context.df.textMuted),
                const SizedBox(width: 10),
                Expanded(child: Text(hint, style: TextStyle(color: context.df.textMuted, fontSize: 15))),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class QuickActionTile extends StatelessWidget {
  const QuickActionTile({super.key, required this.tool});
  final ToolDef tool;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.df.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DfTokens.rLarge), side: BorderSide(color: context.df.border)),
      child: InkWell(
        borderRadius: BorderRadius.circular(DfTokens.rLarge),
        onTap: () => AppNav.openTool(tool),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Column(
            children: [
              DfIconBadge(tool.icon, module: tool.module, size: 36),
              const SizedBox(height: 8),
              Text(tool.title, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: context.tt.labelMedium?.copyWith(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Six module cards (2 columns on phones, 3 on wide screens).
class ModuleGrid extends StatelessWidget {
  const ModuleGrid({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth > 560 ? 3 : 2;
      final textScale = MediaQuery.textScalerOf(context).scale(1);
      return GridView.count(
        crossAxisCount: cols,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 1.45 / textScale.clamp(1.0, 2.0),
        children: [for (final m in ToolRegistry.modules) ModuleCard(module: m)],
      );
    });
  }
}

class ModuleCard extends StatelessWidget {
  const ModuleCard({super.key, required this.module});
  final ModuleDef module;

  @override
  Widget build(BuildContext context) {
    return DfCard(
      padding: const EdgeInsets.all(14),
      onTap: () {
        final home = ToolRegistry.byId('${module.id.toLowerCase()}.home');
        home != null ? AppNav.openTool(home) : Get.toNamed(module.route);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [DfIconBadge(module.icon, module: module.id, size: 36), const Spacer(), Icon(Icons.chevron_right_rounded, color: context.df.textMuted)]),
          const Spacer(),
          Text(module.title, style: context.tt.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text(module.subtitle, style: context.tt.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

class ToolTile extends StatelessWidget {
  const ToolTile({super.key, required this.tool, this.trailing});
  final ToolDef tool;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return DfTile(
      title: tool.title,
      subtitle: tool.subtitle,
      icon: tool.icon,
      module: tool.module,
      trailing: trailing ?? (tool.platform == ToolPlatform.androidLive && GetPlatform.isIOS ? const DfStatusChip('Preview on iOS') : null),
      onTap: () => AppNav.openTool(tool),
    );
  }
}
