import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../favorites/favorites_view.dart';
import '../home/home_view.dart';
import '../settings/settings_view.dart';
import '../tools/tools_view.dart';
import 'shell_nav_bar.dart';

class ShellController extends GetxController {
  static ShellController get to => Get.find();
  final index = 0.obs;
  void go(int i) {
    index.value = i;
  }
}

class ShellBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(ShellController());
  }
}

/// Bottom navigation: Home, Tools, Favorites, Settings (spec §3.2). Each tab keeps its state.
class ShellView extends GetView<ShellController> {
  const ShellView({super.key});

  static const _tabs = [HomeView(), ToolsView(), FavoritesView(), SettingsView()];

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => PopScope(
        canPop: controller.index.value == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) controller.go(0); // back from another tab returns Home before exiting
        },
        child: Scaffold(
          body: IndexedStack(index: controller.index.value, children: _tabs),
          bottomNavigationBar: ShellNavBar(
            index: controller.index.value,
            onSelected: controller.go,
            items: const [
              ShellNavItem('Home', Icons.home_outlined, Icons.home_rounded),
              ShellNavItem('Tools', Icons.grid_view_outlined, Icons.grid_view_rounded),
              ShellNavItem('Favorites', Icons.star_outline_rounded, Icons.star_rounded),
              ShellNavItem('Settings', Icons.settings_outlined, Icons.settings_rounded),
            ],
          ),
        ),
      ),
    );
  }
}
