import 'package:intl/intl.dart';

import '../platform/contracts/device_source.dart';
import '../../app/utils/custom_functions/format.dart';

/// Field keys used by Device Lab in addition to the frozen [DeviceKeys] (native may add more; the UI
/// renders unknown keys generically).
class DevKeys {
  DevKeys._();

  static const storageUsed = 'storage.used';
  static const storageUsedPercent = 'storage.usedPercent';
  static const storageLowSpace = 'storage.lowSpace';
  static const deviceTotal = 'storage.deviceTotal';
  static const deviceFree = 'storage.deviceFree';
  static const publicIp = 'network.publicIp';
  static const vpn = 'network.vpn';

  /// Low-space thresholds used by the "Low space check" (DevFriend heuristic, labelled as such).
  static const lowSpaceFraction = 0.10;
  static const lowSpaceBytes = 1000000000; // 1 GB
}

/// Pure formatting of [DeviceField] values for display and reports. Raw values are never changed:
/// only their presentation (units are always explicit).
class DeviceFormat {
  DeviceFormat._();

  static String sourceLabel(FieldSource s) => switch (s) {
        FieldSource.system => 'System',
        FieldSource.application => 'This app',
        FieldSource.external => 'External lookup',
        FieldSource.unavailable => 'Unavailable',
        FieldSource.restricted => 'Restricted',
      };

  static bool hasValue(DeviceField f) => f.value != null && f.source != FieldSource.unavailable && f.source != FieldSource.restricted;

  /// Display text for one field. [binaryBytes] selects GiB (1024) instead of GB (1000).
  static String value(DeviceField f, {bool binaryBytes = false}) {
    if (!hasValue(f)) return f.source == FieldSource.restricted ? 'Restricted' : 'Unavailable';
    final v = f.value;
    if (v is bool) return boolLabel(f.key, v);
    if (v is List) return v.map((e) => '$e').join(', ');
    final unit = f.unit;
    if (v is num) {
      switch (unit) {
        case 'bytes':
          return Format.bytes(v, binary: binaryBytes);
        case '%':
          return '${number(v)}%';
        case '°C':
          return '${v.toDouble().toStringAsFixed(1)} °C';
        case 'ms':
          return duration(Duration(milliseconds: v.toInt()));
        case 'epochMs':
          return DateFormat.yMMMd().format(DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true).toLocal());
        case 'kbps':
          return v >= 1000 ? '${number(v / 1000, decimals: 1)} Mbps' : '${number(v)} kbps';
        case '×':
          return '${number(v, decimals: 3)}×';
        case '°':
          return '${number(v)}°';
        case null:
        case '':
          return number(v, decimals: 2);
        default:
          return '${number(v, decimals: 2)} $unit';
      }
    }
    final s = '$v';
    return unit == null || unit.isEmpty || unit == 'epochMs' ? s : '$s $unit';
  }

  /// Number without trailing zeros (2.50 -> "2.5", 1.0 -> "1").
  static String number(num v, {int decimals = 1}) {
    if (v is int) return '$v';
    final d = v.toDouble();
    if (!d.isFinite) return '$d';
    if (d == d.roundToDouble()) return d.toInt().toString();
    var s = d.toStringAsFixed(decimals);
    if (s.contains('.')) s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    return s;
  }

  static const _onOffKeys = {'developer.', 'battery.powerSave'};

  static String boolLabel(String key, bool v) {
    if (_onOffKeys.any(key.startsWith)) return v ? 'On' : 'Off';
    return v ? 'Yes' : 'No';
  }

  /// "3 d 4 h", "5 h 12 min", "3 min 4 s", "12 s", "250 ms".
  static String duration(Duration d) {
    if (d.isNegative) return 'Unavailable';
    if (d.inDays > 0) return '${d.inDays} d ${d.inHours % 24} h';
    return Format.duration(d);
  }

  /// Adds values DevFriend computes from same-scope system values (labelled "This app"): used storage
  /// and the low-space check. Used space is only derived when total and available come from the same
  /// filesystem (both read with StatFs on the same path natively), never mixed with other scopes.
  static List<DeviceField> withDerived(DeviceSection s) {
    if (s.id != 'storage') return s.fields;
    final total = s.field(DeviceKeys.storageTotal);
    final avail = s.field(DeviceKeys.storageAvailable);
    final t = total?.value, a = avail?.value;
    if (t is! num || a is! num || t <= 0 || a < 0 || a > t || !hasValue(total!) || !hasValue(avail!)) return s.fields;
    if (s.field(DevKeys.storageUsed) != null) return s.fields;
    final used = t - a;
    final low = a < t * DevKeys.lowSpaceFraction || a < DevKeys.lowSpaceBytes;
    final derived = [
      DeviceField(key: DevKeys.storageUsed, label: 'Internal storage: used', value: used.toInt(), unit: 'bytes', source: FieldSource.application, note: 'Computed as size minus available on the same filesystem'),
      DeviceField(key: DevKeys.storageUsedPercent, label: 'Internal storage: used share', value: double.parse((used * 100 / t).toStringAsFixed(1)), unit: '%', source: FieldSource.application),
      DeviceField(
        key: DevKeys.storageLowSpace,
        label: 'Low space check',
        value: low ? 'Low space' : 'OK',
        source: FieldSource.application,
        note: 'DevFriend flags less than 10% or 1 GB available',
      ),
    ];
    final out = <DeviceField>[];
    for (final f in s.fields) {
      out.add(f);
      if (f.key == DeviceKeys.storageAvailable) out.addAll(derived);
    }
    return out;
  }
}

/// Values shown in the overview header and cards, derived from a snapshot.
class DeviceSummary {
  const DeviceSummary({
    required this.title,
    required this.osLine,
    this.batteryLevel,
    this.batteryStatus,
    this.ramAvailable,
    this.ramTotal,
    this.storageAvailable,
    this.storageTotal,
    this.transport,
    this.validated,
  });

  final String title;
  final String osLine;
  final num? batteryLevel;
  final String? batteryStatus;
  final num? ramAvailable;
  final num? ramTotal;
  final num? storageAvailable;
  final num? storageTotal;
  final String? transport;
  final bool? validated;

  static DeviceField? _find(Map<String, DeviceSection> sections, String section, String key) {
    final f = sections[section]?.field(key);
    return f != null && DeviceFormat.hasValue(f) ? f : null;
  }

  static String? _str(Map<String, DeviceSection> s, String section, String key) => _find(s, section, key)?.value?.toString();
  static num? _num(Map<String, DeviceSection> s, String section, String key) {
    final v = _find(s, section, key)?.value;
    return v is num ? v : null;
  }

  factory DeviceSummary.from(Map<String, DeviceSection> s) {
    final maker = _str(s, 'system', DeviceKeys.manufacturer) ?? _str(s, 'system', DeviceKeys.brand);
    final model = _str(s, 'system', DeviceKeys.model);
    String title;
    if (model == null) {
      title = maker == null ? 'Unknown model' : '$maker device';
    } else if (maker == null || model.toLowerCase().startsWith(maker.toLowerCase())) {
      title = model;
    } else {
      title = '${_cap(maker)} $model';
    }
    final os = _str(s, 'system', DeviceKeys.osName);
    final ver = _str(s, 'system', DeviceKeys.osVersion);
    final sdk = _str(s, 'system', DeviceKeys.sdkInt);
    final abi = _str(s, 'cpu', DeviceKeys.abis)?.split(',').first.trim();
    final parts = <String>[
      if (os != null || ver != null) [os, ver].whereType<String>().join(' '),
      if (sdk != null) 'API $sdk',
      if (abi != null && abi.isNotEmpty) abi,
    ];
    return DeviceSummary(
      title: title,
      osLine: parts.isEmpty ? 'OS version unavailable' : parts.join(' · '),
      batteryLevel: _num(s, 'battery', DeviceKeys.batteryLevel),
      batteryStatus: _str(s, 'battery', DeviceKeys.batteryStatus),
      ramAvailable: _num(s, 'memory', DeviceKeys.ramAvailable),
      ramTotal: _num(s, 'memory', DeviceKeys.ramTotal),
      storageAvailable: _num(s, 'storage', DeviceKeys.storageAvailable),
      storageTotal: _num(s, 'storage', DeviceKeys.storageTotal),
      transport: _str(s, 'network', DeviceKeys.transport),
      validated: switch (_find(s, 'network', DeviceKeys.validated)?.value) { final bool b => b, _ => null },
    );
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}
