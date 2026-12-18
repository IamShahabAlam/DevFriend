/// Multi-file / ZIP import: content detection by schema (never by file name), ZIP guards and conversion
/// to an [ImportBundle] for preview (spec §9.4). Pure Dart; safe to run inside `Isolate.run`.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../app/utils/custom_functions/safe_zip.dart';

import 'curl.dart';
import 'import_types.dart';
import 'model.dart';
import 'openapi_import.dart';
import 'postman.dart';

enum SourceKind { postmanCollection, postmanEnvironment, postmanGlobals, openApi, curl, skipped }

String sourceKindLabel(SourceKind k) => switch (k) {
      SourceKind.postmanCollection => 'Postman collection',
      SourceKind.postmanEnvironment => 'Postman environment',
      SourceKind.postmanGlobals => 'Postman globals',
      SourceKind.openApi => 'OpenAPI / Swagger',
      SourceKind.curl => 'cURL command',
      SourceKind.skipped => 'Skipped',
    };

/// One picked file (or pasted text, with a synthetic name).
class ImportSource {
  const ImportSource(this.name, this.bytes);
  final String name;
  final List<int> bytes;
}

/// One detected item of an import.
class ParsedSource {
  ParsedSource({required this.fileName, required this.kind, this.collection, this.environment, this.skippedReason, List<ImportWarning>? warnings, this.requiredFiles = const []})
      : warnings = warnings ?? [];
  final String fileName;
  final SourceKind kind;
  final ImportedCollection? collection;
  final ImportedEnvironment? environment;
  final String? skippedReason;
  final List<ImportWarning> warnings;

  /// cURL `@file` references the user must choose explicitly.
  final List<String> requiredFiles;
}

class ImportBundle {
  ImportBundle({List<ParsedSource>? items, List<ImportWarning>? warnings})
      : items = items ?? [],
        warnings = warnings ?? [];
  final List<ParsedSource> items;
  final List<ImportWarning> warnings;

  Iterable<ImportedCollection> get collections => items.map((i) => i.collection).whereType<ImportedCollection>();
  Iterable<ImportedEnvironment> get environments => items.where((i) => i.kind == SourceKind.postmanEnvironment).map((i) => i.environment!);
  Iterable<ImportedEnvironment> get globals => items.where((i) => i.kind == SourceKind.postmanGlobals).map((i) => i.environment!);
  Iterable<ParsedSource> get skipped => items.where((i) => i.kind == SourceKind.skipped);

  int get folderCount => collections.fold(0, (n, c) => n + c.folders.length);
  int get requestCount => collections.fold(0, (n, c) => n + c.requests.length);
  int get unsupportedAuthCount => collections.fold(0, (n, c) => n + c.unsupportedAuthCount);
  int get scriptCount => collections.fold(0, (n, c) => n + c.scriptCount);
  int get secretWarningCount =>
      collections.fold(0, (n, c) => n + c.missingSecretCount) + [...environments, ...globals].fold(0, (n, e) => n + e.missingSecretCount);
  List<ImportWarning> get allWarnings => [
        ...warnings,
        for (final i in items) ...[...i.warnings, ...?i.collection?.warnings, ...?i.environment?.warnings],
      ];
  int get errorCount => allWarnings.where((w) => w.severity == ImportSeverity.error).length + skipped.length;
  bool get isEmpty => collections.isEmpty && environments.isEmpty && globals.isEmpty;
}

bool isZip(List<int> bytes) => bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04;

const _textExtensions = ['.json', '.yaml', '.yml', '.txt', '.sh', '.curl'];

/// Reads a ZIP fully in memory through [SafeZip] (entries are never written to disk): path validation
/// (no absolute paths, `..`, drive letters or backslashes), symbolic links rejected, expanded size capped
/// during decompression, entry-count and compression-ratio limits. A violating archive is rejected as a
/// whole with [ImportFormatException]; non-text entries are listed as skipped.
List<ImportSource> readZipEntries(ImportSource zip, List<ParsedSource> skipped, {ImportLimits limits = const ImportLimits(), ImportCancel? cancel}) {
  final List<SafeZipEntry> entries;
  try {
    entries = SafeZip.read(
      zip.bytes is Uint8List ? zip.bytes as Uint8List : Uint8List.fromList(zip.bytes),
      limits: SafeZipLimits(
        maxArchiveBytes: limits.maxInputBytes,
        maxTotalBytes: limits.maxExpandedBytes,
        maxEntryBytes: limits.maxInputBytes,
        maxEntries: limits.maxZipEntries,
        maxRatio: limits.maxCompressionRatio,
      ),
    );
  } on SafeZipException catch (e) {
    throw ImportFormatException('${zip.name} was rejected: ${e.message}');
  }
  final out = <ImportSource>[];
  for (final e in entries) {
    cancel?.check();
    final lower = e.name.toLowerCase();
    if (!_textExtensions.any(lower.endsWith)) {
      skipped.add(ParsedSource(fileName: '${zip.name}/${e.name}', kind: SourceKind.skipped, skippedReason: 'Not a JSON/YAML/text file.'));
      continue;
    }
    out.add(ImportSource('${zip.name}/${e.name}', e.bytes));
  }
  return out;
}

/// Detects and converts every source. Never throws for a single bad file (it is listed as skipped with the
/// reason); throws only for budget violations that make the whole import unsafe, or cancellation.
ImportBundle parseImportSources(List<ImportSource> sources, {ImportLimits limits = const ImportLimits(), ImportCancel? cancel}) {
  final bundle = ImportBundle();
  final total = sources.fold<int>(0, (n, s) => n + s.bytes.length);
  if (total > limits.maxInputBytes) {
    throw ImportLimitException('The selected files are ${(total / (1024 * 1024)).toStringAsFixed(1)} MB; the limit is ${limits.maxInputBytes ~/ (1024 * 1024)} MB. Import fewer files at a time.');
  }
  final queue = <ImportSource>[];
  for (final s in sources) {
    if (isZip(s.bytes)) {
      try {
        queue.addAll(readZipEntries(s, bundle.items, limits: limits, cancel: cancel));
      } on ImportFormatException catch (e) {
        bundle.items.add(ParsedSource(fileName: s.name, kind: SourceKind.skipped, skippedReason: e.message));
      }
    } else {
      queue.add(s);
    }
  }
  var requests = 0;
  for (final s in queue) {
    cancel?.check();
    final item = parseSingleSource(s, limits: limits, cancel: cancel);
    requests += item.collection?.requests.length ?? 0;
    if (requests > limits.maxRequests) {
      throw ImportLimitException('This import contains more than ${limits.maxRequests} requests. Import the files in smaller groups.');
    }
    bundle.items.add(item);
  }
  return bundle;
}

/// Detects one source by content.
ParsedSource parseSingleSource(ImportSource s, {ImportLimits limits = const ImportLimits(), ImportCancel? cancel}) {
  ParsedSource skip(String reason) => ParsedSource(fileName: s.name, kind: SourceKind.skipped, skippedReason: reason);
  if (isZip(s.bytes)) return skip('Nested ZIP archives are not opened.');
  String text;
  try {
    text = utf8.decode(s.bytes);
  } on FormatException {
    return skip('Not UTF-8 text.');
  }
  if (text.startsWith('﻿')) text = text.substring(1);
  final trimmed = text.trimLeft();
  if (trimmed.isEmpty) return skip('The file is empty.');
  if (RegExp(r'^curl(\.exe)?\s', caseSensitive: false).hasMatch(trimmed)) {
    final r = parseCurl(trimmed);
    if (r.request == null) return ParsedSource(fileName: s.name, kind: SourceKind.skipped, skippedReason: r.warnings.isEmpty ? 'Could not parse the cURL command.' : r.warnings.first.message, warnings: r.warnings);
    final req = r.request!;
    final c = ApiCollection(name: req.name.isEmpty ? 'cURL import' : req.name, sourceFormat: 'curl');
    req
      ..collectionId = c.id
      ..order = 0;
    return ParsedSource(fileName: s.name, kind: SourceKind.curl, collection: ImportedCollection(collection: c, requests: [req], warnings: r.warnings), requiredFiles: r.requiredFiles);
  }
  dynamic json;
  var isJson = false;
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    try {
      json = jsonDecode(text);
      isJson = true;
    } on FormatException catch (e) {
      return skip('Invalid JSON: ${e.message}');
    }
  }
  try {
    if (isJson) {
      if (json is! Map) return skip('JSON array is not a supported import format.');
      final m = jsonMap(json);
      if (m['requests'] is List && m['order'] is List) {
        return skip('Postman Collection v1 is not supported. Re-export the collection as v2.1 in Postman.');
      }
      if (postmanCollectionVersion(m) != null) {
        return ParsedSource(fileName: s.name, kind: SourceKind.postmanCollection, collection: importPostmanCollection(m, limits: limits, cancel: cancel, fileName: s.name));
      }
      final scope = postmanVariableScope(m);
      if (scope != null) {
        return ParsedSource(fileName: s.name, kind: scope == 'globals' ? SourceKind.postmanGlobals : SourceKind.postmanEnvironment, environment: importPostmanEnvironment(m, fileName: s.name));
      }
      if (m.containsKey('openapi') || m.containsKey('swagger')) {
        return ParsedSource(fileName: s.name, kind: SourceKind.openApi, collection: convertOpenApi(m, limits: limits, cancel: cancel, fileName: s.name));
      }
      if (m['collections'] is List || m['environments'] is List) {
        return skip('This looks like a Postman data dump in the legacy format. Export collections (v2.1) and environments individually, or use the ZIP from "Export data".');
      }
      return skip('Unknown JSON format (not a Postman collection, environment, globals or OpenAPI document).');
    }
    if (RegExp(r'^(openapi|swagger)\s*:', multiLine: true).hasMatch(text)) {
      final doc = parseOpenApiText(text, limits: limits);
      return ParsedSource(fileName: s.name, kind: SourceKind.openApi, collection: convertOpenApi(doc, limits: limits, cancel: cancel, fileName: s.name));
    }
    return skip('Unknown format. Supported: Postman collection/environment/globals JSON, OpenAPI/Swagger JSON or YAML, cURL.');
  } on ImportFormatException catch (e) {
    return skip(e.message);
  }
}
