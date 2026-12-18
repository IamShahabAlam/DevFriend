import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import 'presentation/general/app_frame/app_frame.dart';
import 'presentation/general/init_bindings/init_bindings.dart';
import 'routes/app_pages.dart';
import 'routes/app_routes.dart';
import 'app/service/service_handler/settings_store.dart';
import 'app/service/getx_service/session_manager.dart';
import 'app/config/app_theme.dart';
import 'app/utils/custom_widgets/df_local.dart';
import 'app/utils/custom_widgets/error_view.dart';

Future<void> main() async {
  await InitBindings().dependencies();

  // Bundled font licenses (OFL) shown in Settings > Open-source licenses.
  LicenseRegistry.addLicense(() async* {
    for (final f in ['Inter', 'JetBrainsMono']) {
      final text = await rootBundle.loadString('assets/fonts/$f-LICENSE.txt');
      yield LicenseEntryWithLineBreaks([f == 'Inter' ? 'Inter font' : 'JetBrains Mono font'], text);
    }
    // Android network engine (native, compiled from android/app/src/main/jni).
    const native = {
      'hev-socks5-tunnel': 'hev-socks5-tunnel-LICENSE.txt',
      'hev-socks5-core': 'hev-socks5-core-LICENSE.txt',
      'hev-task-system': 'hev-task-system-LICENSE.txt',
      'lwIP': 'lwip-LICENSE.txt',
      'libyaml (hev fork)': 'libyaml-LICENSE.txt',
    };
    for (final e in native.entries) {
      yield LicenseEntryWithLineBreaks([e.key], await rootBundle.loadString('assets/licenses/${e.value}'));
    }
  });

  ErrorWidget.builder = (details) => ErrorView(details: details);
  runApp(const DevFriendApp());
}

class DevFriendApp extends StatelessWidget {
  const DevFriendApp({super.key, this.showSplash = true});

  /// Plays the animated splash on start. Widget tests turn it off.
  final bool showSplash;

  @override
  Widget build(BuildContext context) {
    return DfLocal<DevFriendAppController>(
      create: DevFriendAppController.new,
      builder: (_) => GetMaterialApp(
        title: 'DevFriend',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: SettingsStore.to.flutterThemeMode,
        initialRoute: PageNames.shell,
        getPages: appRoutes(),
        defaultTransition: Transition.cupertino,
        builder: (context, child) => AppFrame(showSplash: showSplash, child: child ?? const SizedBox.shrink()),
      ),
    );
  }
}

/// App-level lifecycle, owned by [DevFriendApp] (so it lives exactly as long as the app widget).
///
/// Reconciles native sessions after the first frame and on every resume, so the UI shows the actual
/// native state on a fresh process and never relies on persisted state alone.
class DevFriendAppController extends GetxController with WidgetsBindingObserver {
  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => SessionManager.to.reconcileAll());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) SessionManager.to.reconcileAll();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }
}
