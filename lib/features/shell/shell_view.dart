import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../favorites/favorites_view.dart';
import '../home/home_view.dart';
import '../settings/settings_view.dart';
import '../tools/tools_view.dart';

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
          bottomNavigationBar: NavigationBar(
            selectedIndex: controller.index.value,
            onDestinationSelected: controller.go,
            destinations: const [
              NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded), label: 'Home'),
              NavigationDestination(icon: Icon(Icons.grid_view_outlined), selectedIcon: Icon(Icons.grid_view_rounded), label: 'Tools'),
              NavigationDestination(icon: Icon(Icons.star_outline_rounded), selectedIcon: Icon(Icons.star_rounded), label: 'Favorites'),
              NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings_rounded), label: 'Settings'),
            ],
          ),
        ),
      ),
    );
  }
}
