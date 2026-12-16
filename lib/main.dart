import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import 'app/app_frame.dart';
import 'app/bindings/init_bindings.dart';
import 'app/routes/app_pages.dart';
import 'app/routes/app_routes.dart';
import 'app/stores/settings_store.dart';
import 'core/sessions/session_manager.dart';
import 'core/theme/app_theme.dart';
import 'core/widgets/error_view.dart';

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

class DevFriendApp extends StatefulWidget {
  const DevFriendApp({super.key, this.showSplash = true});

  /// Plays the animated splash on start. Widget tests turn it off.
  final bool showSplash;

  @override
  State<DevFriendApp> createState() => _DevFriendAppState();
}

class _DevFriendAppState extends State<DevFriendApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Recover actual native session state on a fresh process (never from persisted data alone).
    WidgetsBinding.instance.addPostFrameCallback((_) => SessionManager.to.reconcileAll());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) SessionManager.to.reconcileAll();
  }

  @override
  Widget build(BuildContext context) {
    return GetMaterialApp(
      title: 'DevFriend',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: SettingsStore.to.flutterThemeMode,
      initialRoute: PageNames.shell,
      getPages: appRoutes(),
      defaultTransition: Transition.cupertino,
      builder: (context, child) => AppFrame(showSplash: widget.showSplash, child: child ?? const SizedBox.shrink()),
    );
  }
}
