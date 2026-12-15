import 'dart:convert';

import '../../../core/platform/contracts/device_source.dart';
import 'device_format.dart';
import 'device_sections.dart';

/// A hardware test outcome the user reported manually (never inferred).
class ManualTestResult {
  const ManualTestResult({required this.testId, required this.title, required this.passed, required this.label, required this.at});
  final String testId;
  final String title;
  final bool passed;
  final String label; // e.g. "Audible", "Problem found"
  final DateTime at; // UTC

  Map<String, dynamic> toJson() => {'test': testId, 'title': title, 'passed': passed, 'result': label, 'at': at.toUtc().toIso8601String()};
}

/// Privacy policy for reports (spec §8.3): sensitive values are excluded unless the user opts in per field.
class ReportPolicy {
  ReportPolicy._();

  static const _sensitiveKeys = {DeviceKeys.ipv4, DeviceKeys.ipv6, DeviceKeys.ssid, DevKeys.publicIp, 'network.bssid', 'network.mac'};

  /// Defensive: a field counts as sensitive when native flags it OR its key is a known identifier/address,
  /// so a native omission can never leak an identifier into a default report.
  static bool isSensitive(DeviceField f) =>
      f.sensitive || _sensitiveKeys.contains(f.key) || f.key.startsWith('identifiers.') || f.key.startsWith('id.');

  /// Sensitive fields that actually carry a value (the only ones that can be opted in).
  static List<DeviceField> optInCandidates(Iterable<DeviceSection> sections, {DeviceField? publicIp}) => [
        for (final s in sections)
          for (final f in s.fields)
            if (isSensitive(f) && DeviceFormat.hasValue(f)) f,
        if (publicIp != null && DeviceFormat.hasValue(publicIp)) publicIp,
      ];
}

/// Builds the local diagnostic report (DEV-14) as readable text or JSON. Pure and deterministic.
class DeviceReport {
  DeviceReport({
    required this.generatedAt,
    required this.platform,
    required this.appVersion,
    required List<DeviceSection> sections,
    Set<String>? includeSections,
    this.sensitiveOptIn = const {},
    this.binaryBytes = false,
    this.publicIp,
    this.hardware = const [],
  }) : _sections = sections,
       includeSections = includeSections ?? {for (final s in sections) s.id};

  final DateTime generatedAt;
  final String platform;
  final String appVersion;
  final List<DeviceSection> _sections;
  final Set<String> includeSections;
  final Set<String> sensitiveOptIn;
  final bool binaryBytes;
  final DeviceField? publicIp;
  final List<ManualTestResult> hardware;

  static const formatId = 'devfriend.device-report';
  static const formatVersion = 1;

  bool _keep(DeviceField f) => !ReportPolicy.isSensitive(f) || !DeviceFormat.hasValue(f) || sensitiveOptIn.contains(f.key);

  /// Included sections with derived values, sensitive values removed unless opted in.
  List<DeviceSection> get sections {
    final out = <DeviceSection>[];
    for (final s in _sections) {
      if (!includeSections.contains(s.id)) continue;
      final fields = [for (final f in DeviceFormat.withDerived(s)) if (_keep(f)) f];
      if (s.id == 'network' && publicIp != null && _keep(publicIp!)) fields.add(publicIp!);
      out.add(DeviceSection(s.id, fields));
    }
    return out;
  }

  /// Labels of sensitive values left out (listed by name only, never by value).
  List<DeviceField> get excluded => [
        for (final s in _sections)
          if (includeSections.contains(s.id))
            for (final f in s.fields)
              if (!_keep(f)) f,
        if (publicIp != null && includeSections.contains('network') && !_keep(publicIp!)) publicIp!,
      ];

  String get unitsNote => binaryBytes ? 'binary (1 GiB = 1024³ bytes)' : 'decimal (1 GB = 1000³ bytes)';

  String toText() {
    final b = StringBuffer()
      ..writeln('DevFriend device report')
      ..writeln('Generated: ${generatedAt.toUtc().toIso8601String()} (UTC)')
      ..writeln('Platform: $platform')
      ..writeln('DevFriend: $appVersion')
      ..writeln('Storage units: $unitsNote')
      ..writeln('Sources: [System] = OS API, [This app] = DevFriend process or computed by DevFriend, [External lookup] = network service');
    for (final s in sections) {
      b
        ..writeln()
        ..writeln('== ${SectionMeta.of(s.id).title} ==');
      if (s.fields.isEmpty) b.writeln('(no fields reported)');
      for (final f in s.fields) {
        final v = DeviceFormat.value(f, binaryBytes: binaryBytes);
        final note = DeviceFormat.hasValue(f) || f.note == null ? '' : ' - ${f.note}';
        b.writeln('${f.label}: $v [${DeviceFormat.sourceLabel(f.source)}]$note');
      }
    }
    if (hardware.isNotEmpty) {
      b
        ..writeln()
        ..writeln('== Hardware tests (user-reported) ==');
      for (final h in hardware) {
        b.writeln('${h.title}: ${h.label} (${h.at.toUtc().toIso8601String()})');
      }
    }
    final ex = excluded;
    if (ex.isNotEmpty) {
      b
        ..writeln()
        ..writeln('Excluded sensitive fields (not in this report): ${ex.map((f) => f.label).join(', ')}');
    }
    return b.toString().trimRight();
  }

  Map<String, dynamic> toJson() => {
        'format': formatId,
        'version': formatVersion,
        'generatedAt': generatedAt.toUtc().toIso8601String(),
        'platform': platform,
        'app': {'name': 'DevFriend', 'version': appVersion},
        'storageUnits': binaryBytes ? 'binary' : 'decimal',
        'sections': [
          for (final s in sections)
            {
              'id': s.id,
              'title': SectionMeta.of(s.id).title,
              'fields': [
                for (final f in s.fields)
                  {
                    'key': f.key,
                    'label': f.label,
                    'value': _jsonValue(f.value),
                    'unit': f.unit,
                    'display': DeviceFormat.value(f, binaryBytes: binaryBytes),
                    'source': f.source.name,
                    if (f.note != null) 'note': f.note,
                  },
              ],
            },
        ],
        'hardwareTests': [for (final h in hardware) h.toJson()],
        'excludedSensitive': [for (final f in excluded) f.key],
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  static Object? _jsonValue(Object? v) => v is num || v is bool || v is String || v == null ? v : '$v';
}
