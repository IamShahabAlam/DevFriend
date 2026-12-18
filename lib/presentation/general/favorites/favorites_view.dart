import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/navigation.dart';
import '../../../app/service/service_handler/tool_usage_store.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../shell/shell_view.dart';

/// APP-03 Favorites: pinned tools, reorder by drag, unpin, empty state. Opening a favorite never
/// starts a native session by itself.
class FavoritesView extends StatelessWidget {
  const FavoritesView({super.key});

  @override
  Widget build(BuildContext context) {
    final store = ToolUsageStore.to;
    return Scaffold(
      appBar: AppBar(title: const Text('Favorites')),
      body: Obx(() {
        final favs = store.resolve(store.favorites.value);
        if (favs.isEmpty) {
          return DfEmptyState(
            icon: Icons.star_outline_rounded,
            title: 'No favorites yet',
            message: 'Tap the star on any tool to pin it here for one-tap access.',
            action: 'Browse tools',
            onAction: () => ShellController.to.go(1),
          );
        }
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth),
            child: ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              header: Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Drag the handle to reorder.', style: context.tt.bodySmall)),
              itemCount: favs.length,
              onReorder: store.reorderFavorites,
              itemBuilder: (context, i) {
                final t = favs[i];
                return Padding(
                  key: ValueKey(t.id),
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Card(
                    child: DfTile(
                      title: t.title,
                      subtitle: t.subtitle,
                      icon: t.icon,
                      module: t.module,
                      onTap: () => AppNav.openTool(t),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(tooltip: 'Unpin ${t.title}', icon: const Icon(Icons.star_rounded, color: Color(0xFFF5A524)), onPressed: () => store.toggleFavorite(t.id)),
                          ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded))),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
      }),
    );
  }
}
