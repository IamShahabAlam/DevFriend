import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../config/tool_registry.dart';
import '../../service/service_handler/tool_usage_store.dart';
import '../../config/tokens.dart';

/// Standard pushed page: back button, title, module subtitle, optional favorite star,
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
    this.padding = const EdgeInsets.fromLTRB(16, 4, 16, 16),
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
    final module = tool == null ? null : ToolRegistry.module(tool.module).title;
    final sub = subtitle ?? (module == null || module == title ? null : module);
    final content = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth), child: body),
    );
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: kToolbarHeight,
        leading: Navigator.of(context).canPop() ? IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back_rounded), onPressed: () => Navigator.of(context).maybePop()) : null,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700, height: 1.2)),
            if (sub != null) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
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
        icon: Icon(fav ? Icons.star_rounded : Icons.star_outline_rounded, color: fav ? context.df.warning : null),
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
      padding: EdgeInsets.fromLTRB(16, 6, 16, 6 + MediaQuery.viewPaddingOf(context).bottom),
      // Same width as the page content, so the actions stay close to it on tablets and in landscape.
      child: Align(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth),
          child: Row(children: [for (var i = 0; i < children.length; i++) ...[if (i > 0) const SizedBox(width: 12), Expanded(child: children[i])]]),
        ),
      ),
    );
  }
}
