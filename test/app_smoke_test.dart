import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:devfriend/app/config/app_cache.dart';
import 'package:devfriend/app/config/app_strings.dart';
import 'package:devfriend/main.dart';
import 'package:devfriend/presentation/general/auth_views/login/login_view.dart';
import 'package:devfriend/presentation/general/dashboard/dashboard_view.dart';
import 'package:devfriend/presentation/general/init_bindings/init_bindings.dart';
import 'package:devfriend/presentation/general/splash/splash_view.dart';

// End-to-end boot of the real app: InitBindings (DI) -> GetMaterialApp -> Splash -> route by session.
// Catches broken bindings, routes or theme setup that pure unit tests can't see.
void main() {
  const connectivityChannel = MethodChannel('dev.fluttercommunity.plus/connectivity');
  const connectivityStatusChannel = 'dev.fluttercommunity.plus/connectivity_status';

  setUp(() {
    // Fonts come from the network at runtime; never fetch in tests.
    GoogleFonts.config.allowRuntimeFetching = false;

    // No native plugins in widget tests: report "wifi" and an idle connectivity stream.
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(connectivityChannel, (call) async => ['wifi']);
    messenger.setMockStreamHandler(const EventChannel(connectivityStatusChannel), MockStreamHandler.inline(onListen: (_, _) {}));
  });

  tearDown(Get.reset);

  Future<void> bootApp(WidgetTester tester, {Map<String, Object> prefs = const {}}) async {
    SharedPreferences.setMockInitialValues(prefs);
    // Real async IO (Hive, prefs) must run outside the fake-async test zone.
    await tester.runAsync(() => InitBindings().dependencies());
    await tester.pumpWidget(const MyApp());
  }

  // Splash waits AppStrings.splashTime, then the route transition runs.
  Future<void> passSplash(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: AppStrings.splashTime + 100));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('without a session: splash -> login', (tester) async {
    await bootApp(tester);
    expect(find.byType(SplashView), findsOneWidget);

    await passSplash(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(SplashView), findsNothing);
  });

  testWidgets('with a saved token: splash -> dashboard', (tester) async {
    await bootApp(tester, prefs: {AppCache.user.token: 'test-token'});

    await passSplash(tester);
    expect(find.byType(DashBoardScreen), findsOneWidget);
  });

  testWidgets('login form validates required fields before calling the API', (tester) async {
    await bootApp(tester);
    await passSplash(tester);

    await tester.tap(find.text('Login'));
    await tester.pump();

    expect(find.text('Username is required'), findsOneWidget);
    expect(find.text('Password is required'), findsOneWidget);
  });
}
