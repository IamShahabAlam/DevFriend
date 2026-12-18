import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/tool_registry.dart';
import '../../service/service_handler/tool_usage_store.dart';
import '../../config/tokens.dart';

/// Standard pushed page: back button, title, "Module · Platform" subtitle, optional favorite star,
/// scrollable body and an optional persistent bottom primary action (never hidden by the keyboard
/// or scrolling: spec §3.4).
class DfPage extends StatelessWidget {
  const DfPage({
    super.key,
    required this.title,
    this.subtitle,
    this.toolId,
    this.actions = const [],
    required this.body,
    this.bottom,
    this.scrollable = true,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 24),
    this.floatingActionButton,
  });

  final String title;
  final String? subtitle;

  /// Registry tool id: shows the favorite star and resolves the module subtitle.
  final String? toolId;
  final List<Widget> actions;
  final Widget body;

  /// Persistent bottom area, usually [DfPrimaryBar].
  final Widget? bottom;
  final bool scrollable;
  final EdgeInsets padding;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) {
    final tool = toolId == null ? null : ToolRegistry.byId(toolId!);
    final sub = subtitle ?? (tool == null ? null : '${ToolRegistry.module(tool.module).title} · ${GetPlatform.isIOS ? 'iOS' : 'Android'}');
    final content = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth), child: body),
    );
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: sub == null ? kToolbarHeight : 64,
        leading: Navigator.of(context).canPop() ? IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_rounded), onPressed: () => Navigator.of(context).maybePop()) : null,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (sub != null) Text(sub, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
          ],
        ),
        actions: [
          ...actions,
          if (tool != null) FavoriteButton(toolId: tool.id),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: floatingActionButton,
      body: SafeArea(
        top: false,
        bottom: bottom == null,
        child: scrollable ? SingleChildScrollView(padding: padding, child: content) : Padding(padding: padding, child: content),
      ),
      bottomNavigationBar: bottom,
    );
  }
}

class FavoriteButton extends StatelessWidget {
  const FavoriteButton({super.key, required this.toolId});
  final String toolId;

  @override
  Widget build(BuildContext context) {
    final store = ToolUsageStore.to;
    return Obx(() {
      final fav = store.favorites.value.contains(toolId);
      return IconButton(
        tooltip: fav ? 'Remove from favorites' : 'Add to favorites',
        onPressed: () => store.toggleFavorite(toolId),
        icon: Icon(fav ? Icons.star_rounded : Icons.star_outline_rounded, color: fav ? const Color(0xFFF5A524) : null),
      );
    });
  }
}

/// Bottom bar holding the primary action(s). Sits above the system navigation bar and keyboard.
class DfPrimaryBar extends StatelessWidget {
  const DfPrimaryBar({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: context.df.surface, border: Border(top: BorderSide(color: context.df.border))),
      padding: EdgeInsets.fromLTRB(16, 12, 16, 12 + MediaQuery.viewPaddingOf(context).bottom),
      child: Row(children: [for (var i = 0; i < children.length; i++) ...[if (i > 0) const SizedBox(width: 12), Expanded(child: children[i])]]),
    );
  }
}
