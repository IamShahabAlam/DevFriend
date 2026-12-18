import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';

import 'package:devfriend/presentation/general/init_bindings/init_bindings.dart';
import 'package:devfriend/app/service/getx_service/secure_store.dart';
import 'package:devfriend/main.dart';

import 'fake_engines.dart';

/// Test harness: real InitBindings with a temp Hive directory, in-memory secure storage and fake
/// native engines. Use [bootServices] for unit tests (file-backed Hive, survives [restart]) and
/// [pumpApp] for widget tests (in-memory Hive, because file I/O never completes in fake-async).
class TestEnv {
  TestEnv._(this.dir, this.secure, this.engines);

  final Directory dir;
  final MemorySecureStore secure;
  final FakeEngines engines;

  static Future<TestEnv> bootServices({MemorySecureStore? secure, Directory? dir, FakeEngines? engines, bool inMemory = false}) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _mockPlatformChannels();
    final d = dir ?? Directory.systemTemp.createTempSync('devfriend_test');
    final s = secure ?? MemorySecureStore();
    final e = engines ?? FakeEngines();
    await InitBindings(secureStore: s, hivePath: d.path, hiveInMemory: inMemory, engines: e.toPlatformEngines()).dependencies();
    return TestEnv._(d, s, e);
  }

  /// Simulates an app restart: closes Hive, clears GetX, boots again on the same data + keys.
  Future<TestEnv> restart() async {
    await Hive.close();
    Get.reset();
    return bootServices(secure: secure, dir: dir, engines: FakeEngines());
  }

  Future<void> dispose() async {
    await Hive.close();
    Get.reset();
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows may hold a just-closed box file briefly; the OS temp dir is cleaned up later.
    }
  }

  static void _mockPlatformChannels() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/connectivity'), (_) async => ['wifi']);
    m.setMockStreamHandler(const EventChannel('dev.fluttercommunity.plus/connectivity_status'), MockStreamHandler.inline(onListen: (_, _) {}));
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => Directory.systemTemp.path);
  }
}

/// Boots services outside the fake-async zone and pumps the real app.
Future<TestEnv> pumpApp(WidgetTester tester, {FakeEngines? engines, bool showSplash = false}) async {
  final env = (await tester.runAsync(() => TestEnv.bootServices(engines: engines, inMemory: true)))!;
  await tester.pumpWidget(DevFriendApp(showSplash: showSplash));
  await tester.pump();
  return env;
}
