import 'dart:io';

import 'package:devfriend/app/service/data_events.dart';
import 'package:devfriend/routes/app_pages.dart';
import 'package:devfriend/app/service/service_handler/settings_store.dart';
import 'package:devfriend/domain/platform/contracts/device_source.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/services/device_lab/public_ip_service.dart';
import 'package:devfriend/presentation/device_lab/hardware/display_test_view.dart';
import 'package:devfriend/presentation/device_lab/hardware/hardware_hub_view.dart';
import 'package:devfriend/presentation/device_lab/hardware/mic_test_view.dart';
import 'package:devfriend/presentation/device_lab/report_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:record/record.dart';

import '../../helpers/fake_engines.dart';
import '../../helpers/test_app.dart';

/// Android-like snapshot including unavailable/restricted/sensitive fields.
class RichDeviceSource extends FakeDeviceSource {
  bool fail = false;
  int calls = 0;

  static const _data = <String, List<DeviceField>>{
    'system': [
      DeviceField(key: DeviceKeys.manufacturer, label: 'Manufacturer', value: 'Google'),
      DeviceField(key: DeviceKeys.model, label: 'Model', value: 'Pixel 8'),
      DeviceField(key: DeviceKeys.osName, label: 'Operating system', value: 'Android'),
      DeviceField(key: DeviceKeys.osVersion, label: 'Android version', value: '16'),
      DeviceField(key: DeviceKeys.sdkInt, label: 'API level', value: 36),
    ],
    'memory': [
      DeviceField(key: DeviceKeys.ramTotal, label: 'Total RAM', value: 8000000000, unit: 'bytes'),
      DeviceField(key: DeviceKeys.ramAvailable, label: 'Available RAM', value: 3200000000, unit: 'bytes'),
    ],
    'storage': [
      DeviceField(key: DeviceKeys.storageTotal, label: 'Internal storage (commonly called ROM): size', value: 128000000000, unit: 'bytes'),
      DeviceField(key: DeviceKeys.storageAvailable, label: 'Internal storage: available', value: 42000000000, unit: 'bytes'),
    ],
    'battery': [
      DeviceField(key: DeviceKeys.batteryLevel, label: 'Charge', value: 84, unit: '%'),
      DeviceField(key: DeviceKeys.batteryStatus, label: 'Status', value: 'Charging'),
      DeviceField(key: DeviceKeys.batteryCycleCount, label: 'Charge cycles', source: FieldSource.unavailable, note: 'Requires Android 14 or later'),
    ],
    'cpu': [DeviceField(key: DeviceKeys.abis, label: 'Supported ABIs', value: 'arm64-v8a')],
    'network': [
      DeviceField(key: DeviceKeys.transport, label: 'Transport', value: 'Wi-Fi'),
      DeviceField(key: DeviceKeys.validated, label: 'Internet validated by OS', value: true),
      DeviceField(key: DeviceKeys.ipv4, label: 'Local IPv4', value: '192.0.2.10', sensitive: true),
      DeviceField(key: DeviceKeys.ssid, label: 'Wi-Fi network name (SSID)', source: FieldSource.restricted, sensitive: true, note: 'Needs location permission'),
    ],
    'display': [],
    'identifiers': [
      DeviceField(key: 'identifiers.imei', label: 'IMEI', source: FieldSource.restricted, sensitive: true, note: 'Android 10 and later do not give ordinary apps access to the IMEI.'),
    ],
    'developer': [DeviceField(key: DeviceKeys.developerOptions, label: 'Developer options', value: true)],
    'updates': [],
  };

  /// Replaces the whole snapshot (sections not listed are empty).
  Map<String, List<DeviceField>>? replaced;

  @override
  Future<List<DeviceSection>> snapshot(List<String> sectionIds) async {
    calls++;
    if (fail) throw PlatformException(code: 'DEVICE_ERROR', message: 'boom');
    final data = replaced ?? _data;
    return [for (final id in sectionIds) DeviceSection(id, data[id] ?? const [])];
  }

  @override
  Future<List<InstalledApp>> installedApps() async => const [
        InstalledApp(packageName: 'com.android.settings', label: 'Settings', isSystem: true, versionName: '16'),
        InstalledApp(packageName: 'com.example.notes', label: 'Notes', versionName: '2.1', permissions: [AppPermission('android.permission.CAMERA', true)]),
        InstalledApp(packageName: 'org.mozilla.firefox', label: 'Firefox', versionName: '130'),
      ];
}

class RichEngines extends FakeEngines {
  final _rich = RichDeviceSource();
  @override
  RichDeviceSource get device => _rich;
}

Future<void> open(WidgetTester tester, String route) async {
  Get.toNamed(route);
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('display test: each tap shows the next color, the last tap ends the test', (tester) async {
    final env = await pumpApp(tester);
    Get.to<void>(() => const DisplayTestView(), binding: DisplayTestBinding());
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.text('Start color patterns'));
    await tester.pump();
    Color background() => tester.widget<Scaffold>(find.byType(Scaffold).last).backgroundColor!;
    for (var i = 0; i < DisplayPattern.all.length; i++) {
      final p = DisplayPattern.all[i];
      expect(background(), p.color, reason: 'pattern ${i + 1} should be ${p.name}');
      expect(find.text('Exit · ${p.name} ${i + 1}/${DisplayPattern.all.length}'), findsOneWidget);
      await tester.tapAt(tester.getCenter(find.byType(Scaffold).last));
      await tester.pump();
    }
    expect(find.text('Start color patterns'), findsOneWidget); // back on the intro after the last color
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('overview shows real snapshot values, sources and cards', (tester) async {
    final engines = RichEngines();
    final env = await pumpApp(tester, engines: engines);
    await open(tester, PageNames.device);
    expect(find.text('Google Pixel 8'), findsOneWidget);
    expect(find.text('Android 16 · API 36 · arm64-v8a'), findsOneWidget);
    expect(find.text('84%'), findsOneWidget);
    expect(find.text('Internal storage (commonly called ROM)'), findsOneWidget);
    expect(find.text('42.0 GB free'), findsOneWidget);
    expect(find.text('3.2 GB available'), findsOneWidget);
    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(find.text('Device information'), findsOneWidget);
    // live sampling: memory + battery re-read only while visible
    final before = engines.device.calls;
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(engines.device.calls, greaterThan(before));
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('detail shows unavailable and restricted reasons with source labels', (tester) async {
    final env = await pumpApp(tester, engines: RichEngines());
    Get.toNamed(PageNames.devDetail, arguments: 'identifiers');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('IMEI'), findsOneWidget);
    expect(find.text('Restricted'), findsWidgets);
    expect(find.text('Android 10 and later do not give ordinary apps access to the IMEI.'), findsOneWidget);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    Get.toNamed(PageNames.devDetail, arguments: 'battery');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Unavailable'), findsWidgets);
    expect(find.text('Requires Android 14 or later'), findsOneWidget);
    expect(find.text('System'), findsWidgets);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('overview error state offers retry', (tester) async {
    final engines = RichEngines();
    engines.device.fail = true;
    final env = await pumpApp(tester, engines: engines);
    await open(tester, PageNames.device);
    expect(find.text('Could not read this device'), findsOneWidget);
    expect(find.textContaining('boom'), findsOneWidget);
    engines.device.fail = false;
    await tester.tap(find.text('Try again'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Google Pixel 8'), findsOneWidget);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('apps list search filters by name and package', (tester) async {
    final env = await pumpApp(tester, engines: RichEngines());
    await open(tester, PageNames.devApps);
    expect(find.text('3 of 3 apps'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'mozilla');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('1 of 3 apps'), findsOneWidget);
    expect(find.text('Firefox'), findsOneWidget);
    expect(find.text('Notes'), findsNothing);
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('No matching apps'), findsOneWidget);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('report excludes sensitive fields until the user opts in', (tester) async {
    final env = await pumpApp(tester, engines: RichEngines());
    await open(tester, PageNames.devReport);
    final c = Get.find<ReportController>();
    expect(c.content, isNot(contains('192.0.2.10')));
    expect(c.content, contains('Excluded sensitive fields'));
    final toggle = find.byKey(const ValueKey('optin-${DeviceKeys.ipv4}'));
    await tester.scrollUntilVisible(toggle, 200, scrollable: find.byType(Scrollable).first);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(c.content, contains('192.0.2.10'));
    expect(find.textContaining('192.0.2.10'), findsWidgets);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('developer settings falls back to instructions when not resolvable', (tester) async {
    final engines = RichEngines();
    engines.device.settingsResolvable = false;
    final env = await pumpApp(tester, engines: engines);
    await open(tester, PageNames.devDeveloper);
    expect(find.text('On'), findsWidgets); // developer options status from snapshot
    await tester.tap(find.text('Developer options').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(engines.device.opened, contains(SettingsTarget.developer));
    expect(find.textContaining('Build number'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pump(const Duration(milliseconds: 500));
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('developer settings opens the system screen when it resolves (no instructions)', (tester) async {
    final engines = RichEngines();
    final env = await pumpApp(tester, engines: engines);
    await open(tester, PageNames.devDeveloper);
    await tester.tap(find.text('Developer options').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(engines.device.opened, [SettingsTarget.developer]);
    expect(find.text('Done'), findsNothing);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('overview cards show Unavailable with an Unavailable source when values are missing', (tester) async {
    final engines = RichEngines();
    engines.device.replaced = {
      'system': const [DeviceField(key: DeviceKeys.model, label: 'Model', value: 'Pixel 8')],
      'battery': const [DeviceField(key: DeviceKeys.batteryLevel, label: 'Charge', unit: '%', source: FieldSource.unavailable, note: 'Not reported')],
      'memory': const [DeviceField(key: DeviceKeys.ramAvailable, label: 'Available RAM', unit: 'bytes', source: FieldSource.restricted, note: 'Blocked')],
    };
    final env = await pumpApp(tester, engines: engines);
    await open(tester, PageNames.device);
    expect(find.text('Pixel 8'), findsOneWidget);
    expect(find.text('OS version unavailable'), findsOneWidget);
    // battery, storage, RAM and network cards all report Unavailable (value and source label)
    expect(find.text('Unavailable'), findsNWidgets(8));
    expect(find.text('Status unavailable'), findsOneWidget);
    expect(find.text('84%'), findsNothing);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('storage detail follows the unit setting and labels computed values', (tester) async {
    final env = await pumpApp(tester, engines: RichEngines());
    Get.toNamed(PageNames.devDetail, arguments: 'storage');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('128.0 GB'), findsOneWidget);
    expect(find.text('86.0 GB'), findsOneWidget); // used = size - available, same filesystem
    expect(find.text('This app'), findsWidgets); // computed values are not labelled System
    await tester.runAsync(() => SettingsStore.to.storageUnit.save('binary'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('119.2 GiB'), findsOneWidget);
    await tester.runAsync(() => SettingsStore.to.storageUnit.save('decimal'));
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('network detail discloses the public IP endpoint and never looks it up by itself', (tester) async {
    final env = await pumpApp(tester, engines: RichEngines());
    Get.toNamed(PageNames.devDetail, arguments: 'network');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final ip = PublicIpService.to;
    expect(find.textContaining(ip.endpoint), findsOneWidget);
    expect(find.text('Look up public IP'), findsOneWidget);
    expect(ip.result.value, isNull);
    expect(ip.busy.value, isFalse);
    // sensitive local address is shown on screen (with the Sensitive chip) but never copied in "Copy section"
    expect(find.textContaining('Sensitive'), findsWidgets);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('report Save writes an app-private file and a savedArtifacts record with a relative fileRef', (tester) async {
    final env = await pumpApp(tester, engines: RichEngines());
    await open(tester, PageNames.devReport);
    final c = Get.find<ReportController>();
    await tester.runAsync(c.save);
    await tester.pump(const Duration(milliseconds: 100));
    final box = (await tester.runAsync(() => HiveService.to.box(Boxes.savedArtifacts)))!;
    expect(box.length, 1);
    final rec = Map<String, dynamic>.from(box.values.single as Map);
    expect(box.keys.single, rec['id']);
    expect(rec['schema'], 1);
    expect(rec['createdAt'], isA<String>());
    expect(rec['updatedAt'], isA<String>());
    final ref = rec[fileRefKey] as String;
    expect(ref, startsWith('artifacts/'));
    expect(File(ref).isAbsolute, isFalse);
    final file = File('${Directory.systemTemp.path}/$ref');
    final text = (await tester.runAsync(file.readAsString))!;
    expect(text, contains('DevFriend device report'));
    expect(text, isNot(contains('192.0.2.10')), reason: 'sensitive values stay out of a default saved report');
    await tester.runAsync(file.delete);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });

  testWidgets('microphone test shows the permission-denied state with retry and settings', (tester) async {
    final env = await pumpApp(tester, engines: RichEngines());
    final rec = DeniedRecorder();
    Get.put(MicTestController(recorder: rec));
    Get.to<void>(() => const MicTestView(), routeName: '/dev/hardware/microphone');
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.text('Start recording'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(rec.asked, 1);
    expect(find.text('Microphone permission needed'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Open settings'), findsOneWidget);
    expect(find.text('Stop recording'), findsNothing);
    await tester.tap(find.text('Try again'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(rec.asked, 2);
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    await env.dispose();
  });

  testWidgets('Device Lab screens fit 320 px at 200% text scale', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final env = await pumpApp(tester, engines: RichEngines());
    for (final r in [PageNames.device, PageNames.devDeveloper, PageNames.devApps, PageNames.devReport]) {
      await open(tester, r);
      expect(tester.takeException(), isNull, reason: r);
      Get.back<void>();
      await tester.pump(const Duration(milliseconds: 500));
    }
    for (final s in ['system', 'storage', 'network', 'display', 'identifiers']) {
      Get.toNamed(PageNames.devDetail, arguments: s);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull, reason: 'detail $s');
      Get.back<void>();
      await tester.pump(const Duration(milliseconds: 500));
    }
    await open(tester, PageNames.devHardware);
    expect(tester.takeException(), isNull, reason: 'hardware hub');
    for (final t in Get.find<HardwareHubController>().tests) {
      t.open();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(tester.takeException(), isNull, reason: 'hardware ${t.id}');
      Get.back<void>();
      await tester.pump(const Duration(milliseconds: 500));
    }
    Get.back<void>();
    await tester.pump(const Duration(milliseconds: 500));
    await env.dispose();
  });
}

/// Recorder whose permission request is always refused (the OS dialog was denied).
class DeniedRecorder implements AudioRecorder {
  int asked = 0;

  @override
  Future<bool> hasPermission({bool request = true}) async {
    asked++;
    return false;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
