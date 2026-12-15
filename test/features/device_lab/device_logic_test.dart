import 'dart:convert';
import 'dart:typed_data';

import 'package:devfriend/core/platform/contracts/device_source.dart';
import 'package:devfriend/features/device_lab/logic/apps_filter.dart';
import 'package:devfriend/features/device_lab/logic/dev_shortcuts.dart';
import 'package:devfriend/features/device_lab/logic/device_format.dart';
import 'package:devfriend/features/device_lab/logic/device_report.dart';
import 'package:devfriend/features/device_lab/logic/touch_grid.dart';
import 'package:devfriend/features/device_lab/logic/wav_tone.dart';
import 'package:flutter_test/flutter_test.dart';

DeviceField fld(String key, Object? value, {String? unit, FieldSource source = FieldSource.system, bool sensitive = false, String label = 'L', String? note}) =>
    DeviceField(key: key, label: label, value: value, unit: unit, source: source, sensitive: sensitive, note: note);

void main() {
  group('DeviceFormat.value', () {
    test('bytes follow the decimal/binary setting', () {
      final f = fld('storage.total', 128000000000, unit: 'bytes');
      expect(DeviceFormat.value(f), '128.0 GB');
      expect(DeviceFormat.value(f, binaryBytes: true), '119.2 GiB');
    });

    test('percent, temperature, voltage, kbps and scale', () {
      expect(DeviceFormat.value(fld('battery.level', 84, unit: '%')), '84%');
      expect(DeviceFormat.value(fld('battery.temperature', 31.4, unit: '°C')), '31.4 °C');
      expect(DeviceFormat.value(fld('battery.voltage', 4123, unit: 'mV')), '4123 mV');
      expect(DeviceFormat.value(fld('network.linkDownKbps', 30000, unit: 'kbps')), '30 Mbps');
      expect(DeviceFormat.value(fld('network.linkUpKbps', 512, unit: 'kbps')), '512 kbps');
      expect(DeviceFormat.value(fld('display.density', 2.625, unit: '×')), '2.625×');
      expect(DeviceFormat.value(fld('display.fontScale', 1.0, unit: '×')), '1×');
      expect(DeviceFormat.value(fld('display.refreshRate', 60.0, unit: 'Hz')), '60 Hz');
    });

    test('durations including days', () {
      expect(DeviceFormat.value(fld('system.uptime', 3 * 86400000 + 4 * 3600000, unit: 'ms')), '3 d 4 h');
      expect(DeviceFormat.value(fld('system.uptime', 65000, unit: 'ms')), '1 min 5 s');
    });

    test('booleans use On/Off for settings and Yes/No otherwise', () {
      expect(DeviceFormat.value(fld('developer.adb', true)), 'On');
      expect(DeviceFormat.value(fld('battery.powerSave', false)), 'Off');
      expect(DeviceFormat.value(fld('network.metered', false)), 'No');
    });

    test('unavailable and restricted never show a value', () {
      expect(DeviceFormat.value(fld('battery.health', null, source: FieldSource.unavailable)), 'Unavailable');
      expect(DeviceFormat.value(fld('identifiers.imei', null, source: FieldSource.restricted)), 'Restricted');
      // a value with an unavailable source is still not shown
      expect(DeviceFormat.value(fld('x', 5, source: FieldSource.unavailable)), 'Unavailable');
    });

    test('source labels', () {
      expect(DeviceFormat.sourceLabel(FieldSource.application), 'This app');
      expect(DeviceFormat.sourceLabel(FieldSource.external), 'External lookup');
    });
  });

  group('Derived storage', () {
    DeviceSection storage(num total, num avail) => DeviceSection('storage', [
          fld(DeviceKeys.storageTotal, total, unit: 'bytes'),
          fld(DeviceKeys.storageAvailable, avail, unit: 'bytes'),
          fld(DeviceKeys.storageScope, '/data'),
        ]);

    test('used is total minus available of the same filesystem, labelled as computed', () {
      final out = DeviceFormat.withDerived(storage(100000000000, 25000000000));
      final used = out.firstWhere((f) => f.key == DevKeys.storageUsed);
      expect(used.value, 75000000000);
      expect(used.source, FieldSource.application);
      expect(out.firstWhere((f) => f.key == DevKeys.storageUsedPercent).value, 75.0);
      expect(out.firstWhere((f) => f.key == DevKeys.storageLowSpace).value, 'OK');
      // inserted right after "available"
      expect(out.indexWhere((f) => f.key == DevKeys.storageUsed), out.indexWhere((f) => f.key == DeviceKeys.storageAvailable) + 1);
    });

    test('low space below 10% or 1 GB', () {
      expect(DeviceFormat.withDerived(storage(100000000000, 5000000000)).firstWhere((f) => f.key == DevKeys.storageLowSpace).value, 'Low space');
      expect(DeviceFormat.withDerived(storage(5000000000, 900000000)).firstWhere((f) => f.key == DevKeys.storageLowSpace).value, 'Low space');
    });

    test('no derivation from missing or inconsistent values', () {
      expect(DeviceFormat.withDerived(storage(10, 20)).any((f) => f.key == DevKeys.storageUsed), isFalse);
      final missing = DeviceSection('storage', [fld(DeviceKeys.storageTotal, 100, unit: 'bytes'), fld(DeviceKeys.storageAvailable, null, source: FieldSource.unavailable)]);
      expect(DeviceFormat.withDerived(missing).any((f) => f.key == DevKeys.storageUsed), isFalse);
      final other = DeviceSection('memory', [fld(DeviceKeys.ramTotal, 100)]);
      expect(DeviceFormat.withDerived(other), other.fields);
    });
  });

  group('DeviceSummary', () {
    test('title avoids repeating the manufacturer and builds the OS line', () {
      final s = DeviceSummary.from({
        'system': DeviceSection('system', [
          fld(DeviceKeys.manufacturer, 'Google'),
          fld(DeviceKeys.model, 'sdk_gphone64_x86_64'),
          fld(DeviceKeys.osName, 'Android'),
          fld(DeviceKeys.osVersion, '16'),
          fld(DeviceKeys.sdkInt, 36),
        ]),
        'cpu': DeviceSection('cpu', [fld(DeviceKeys.abis, 'x86_64, arm64-v8a')]),
        'network': DeviceSection('network', [fld(DeviceKeys.transport, 'Wi-Fi'), fld(DeviceKeys.validated, true)]),
      });
      expect(s.title, 'Google sdk_gphone64_x86_64');
      expect(s.osLine, 'Android 16 · API 36 · x86_64');
      expect(s.transport, 'Wi-Fi');
      expect(s.validated, isTrue);
      expect(s.batteryLevel, isNull);
      final p = DeviceSummary.from({'system': DeviceSection('system', [fld(DeviceKeys.manufacturer, 'Google'), fld(DeviceKeys.model, 'Google Pixel 8')])});
      expect(p.title, 'Google Pixel 8');
    });

    test('missing data is explicit', () {
      final s = DeviceSummary.from({});
      expect(s.title, 'Unknown model');
      expect(s.osLine, 'OS version unavailable');
    });
  });

  group('DeviceReport', () {
    final sections = [
      DeviceSection('system', [fld(DeviceKeys.model, 'Pixel', label: 'Model')]),
      DeviceSection('network', [
        fld(DeviceKeys.transport, 'Wi-Fi', label: 'Transport'),
        fld(DeviceKeys.ipv4, '192.0.2.10', label: 'Local IPv4', sensitive: true),
        fld(DeviceKeys.ssid, 'HomeNet', label: 'Wi-Fi network name (SSID)'), // not flagged natively: policy still treats as sensitive
      ]),
      DeviceSection('identifiers', [fld('identifiers.imei', null, label: 'IMEI', source: FieldSource.restricted, sensitive: true, note: 'Restricted by OS')]),
    ];
    final at = DateTime.utc(2026, 12, 15, 10);
    const publicIp = DeviceField(key: DevKeys.publicIp, label: 'Public IP', value: '203.0.113.7', source: FieldSource.external, sensitive: true);

    test('sensitive values are excluded by default (text and JSON)', () {
      final r = DeviceReport(generatedAt: at, platform: 'Android', appVersion: '1.0.0 (1)', sections: sections, publicIp: publicIp);
      final text = r.toText();
      expect(text, contains('Model: Pixel [System]'));
      expect(text, isNot(contains('192.0.2.10')));
      expect(text, isNot(contains('HomeNet')));
      expect(text, isNot(contains('203.0.113.7')));
      expect(text, contains('IMEI: Restricted [Restricted] - Restricted by OS'));
      expect(text, contains('Excluded sensitive fields (not in this report): Local IPv4, Wi-Fi network name (SSID), Public IP'));
      final json = jsonEncode(r.toJson());
      expect(json, isNot(contains('192.0.2.10')));
      expect(json, isNot(contains('HomeNet')));
      expect(r.toJson()['excludedSensitive'], [DeviceKeys.ipv4, DeviceKeys.ssid, DevKeys.publicIp]);
      expect(r.toJson()['format'], DeviceReport.formatId);
      expect(r.toJson()['generatedAt'], '2026-12-15T10:00:00.000Z');
    });

    test('opt-in per field includes only that value', () {
      final r = DeviceReport(generatedAt: at, platform: 'Android', appVersion: '1', sections: sections, sensitiveOptIn: {DeviceKeys.ipv4}, publicIp: publicIp);
      final text = r.toText();
      expect(text, contains('192.0.2.10'));
      expect(text, isNot(contains('HomeNet')));
      expect(r.excluded.map((f) => f.key), [DeviceKeys.ssid, DevKeys.publicIp]);
      final withIp = DeviceReport(generatedAt: at, platform: 'Android', appVersion: '1', sections: sections, sensitiveOptIn: {DevKeys.publicIp}, publicIp: publicIp);
      expect(withIp.toText(), contains('Public IP: 203.0.113.7 [External lookup]'));
    });

    test('section toggles and hardware results', () {
      final r = DeviceReport(
        generatedAt: at,
        platform: 'Android',
        appVersion: '1',
        sections: sections,
        includeSections: {'system'},
        hardware: [ManualTestResult(testId: 'speaker', title: 'Speaker', passed: true, label: 'Audible', at: at)],
      );
      final text = r.toText();
      expect(text, contains('== Device information =='));
      expect(text, isNot(contains('== Network ==')));
      expect(text, isNot(contains('Excluded sensitive'))); // network not included at all
      expect(text, contains('Speaker: Audible'));
      expect((r.toJson()['hardwareTests'] as List).single['result'], 'Audible');
    });

    test('opt-in candidates are only sensitive fields that have a value', () {
      final c = ReportPolicy.optInCandidates(sections, publicIp: publicIp).map((f) => f.key).toList();
      expect(c, [DeviceKeys.ipv4, DeviceKeys.ssid, DevKeys.publicIp]);
    });
  });

  group('WavTone', () {
    test('valid 16-bit mono PCM header and length', () {
      final b = WavTone.sine(frequency: 1000, duration: const Duration(milliseconds: 500), sampleRate: 8000);
      final d = ByteData.sublistView(b);
      expect(String.fromCharCodes(b.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(b.sublist(8, 12)), 'WAVE');
      expect(d.getUint16(22, Endian.little), 1); // mono
      expect(d.getUint32(24, Endian.little), 8000);
      expect(d.getUint16(34, Endian.little), 16);
      expect(d.getUint32(40, Endian.little), 4000 * 2);
      expect(b.length, 44 + 8000);
      expect(d.getUint32(4, Endian.little), b.length - 8);
    });

    test('amplitude is bounded and fades from silence', () {
      final b = WavTone.sine(duration: const Duration(milliseconds: 200), amplitude: 0.3);
      final d = ByteData.sublistView(b);
      var peak = 0;
      for (var i = 44; i < b.length; i += 2) {
        peak = d.getInt16(i, Endian.little).abs() > peak ? d.getInt16(i, Endian.little).abs() : peak;
      }
      expect(peak, lessThanOrEqualTo((0.3 * 32767).round()));
      expect(peak, greaterThan(9000));
      expect(d.getInt16(44, Endian.little), 0);
    });

    test('rejects invalid frequency', () {
      expect(() => WavTone.sine(frequency: 0), throwsArgumentError);
      expect(() => WavTone.sine(frequency: 30000), throwsArgumentError);
    });
  });

  group('TouchGrid', () {
    test('cells, coverage and multi-touch count', () {
      final g = TouchGrid(cols: 4, rows: 2);
      expect(g.cellAt(0, 0, 400, 200), 0);
      expect(g.cellAt(399.9, 199.9, 400, 200), 7);
      expect(g.cellAt(-1, 0, 400, 200), isNull);
      expect(g.cellAt(400, 0, 400, 200), isNull);
      expect(g.mark(150, 50, 400, 200), isTrue);
      expect(g.mark(160, 60, 400, 200), isFalse);
      expect(g.coverage, 1 / 8);
      g
        ..pointerDown(1)
        ..pointerDown(2)
        ..pointerUp(1)
        ..pointerDown(3);
      expect(g.activePointers, 2);
      expect(g.maxSimultaneous, 2);
      g.reset();
      expect(g.touched, isEmpty);
      expect(g.maxSimultaneous, 0);
    });

    test('dimensions keep at least 3x3', () {
      expect(TouchGrid.dimensionsFor(100, 100), (3, 3));
      expect(TouchGrid.dimensionsFor(480, 960), (10, 20));
    });
  });

  group('Apps filter & shortcuts', () {
    const apps = [
      InstalledApp(packageName: 'com.android.settings', label: 'Settings', isSystem: true),
      InstalledApp(packageName: 'com.example.notes', label: 'Notes'),
    ];

    test('search by label or package, system toggle', () {
      expect(AppsFilter.apply(apps, 'NOTE').single.label, 'Notes');
      expect(AppsFilter.apply(apps, 'com.android').single.label, 'Settings');
      expect(AppsFilter.apply(apps, ''), hasLength(2));
      expect(AppsFilter.apply(apps, '', includeSystem: false).single.label, 'Notes');
      expect(AppsFilter.apply(apps, 'zzz'), isEmpty);
      expect(AppsFilter.shortPermission('android.permission.CAMERA'), 'CAMERA');
      expect(AppsFilter.shortPermission('CUSTOM'), 'CUSTOM');
    });

    test('every instruction list has 2-4 steps', () {
      for (final s in [...DevShortcuts.android, ...DevShortcuts.ios]) {
        expect(s.steps.length, inInclusiveRange(2, 4), reason: s.id);
      }
      for (final t in SettingsTarget.values) {
        expect(DevShortcuts.stepsFor(t).length, inInclusiveRange(2, 4), reason: 'android $t');
        expect(DevShortcuts.stepsFor(t, ios: true).length, inInclusiveRange(2, 4), reason: 'ios $t');
      }
    });
  });
}
