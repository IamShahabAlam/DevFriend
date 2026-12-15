/// Types shared by every importer (Postman, environments, cURL, OpenAPI, ZIP). Pure Dart.
library;

import 'model.dart';

enum ImportSeverity { info, warning, error }

class ImportWarning {
  const ImportWarning(this.message, {this.severity = ImportSeverity.warning, this.where});
  final String message;
  final ImportSeverity severity;

  /// Human location, e.g. `Users / Create user` or a file name.
  final String? where;

  @override
  String toString() => where == null ? message : '$where: $message';
}

/// Import budgets (spec §9.4).
class ImportLimits {
  const ImportLimits({
    this.maxInputBytes = 50 * 1024 * 1024,
    this.maxExpandedBytes = 200 * 1024 * 1024,
    this.maxRequests = 10000,
    this.maxDepth = 50,
    this.maxZipEntries = 5000,
    this.maxCompressionRatio = 200,
    this.maxRefDepth = 32,
    this.maxNodes = 2000000,
  });
  final int maxInputBytes;
  final int maxExpandedBytes;
  final int maxRequests;

  /// Folder nesting levels.
  final int maxDepth;
  final int maxZipEntries;

  /// Uncompressed:compressed ratio per entry above which the entry is rejected (zip bomb guard).
  final int maxCompressionRatio;

  /// OpenAPI `$ref` resolution depth.
  final int maxRefDepth;

  /// Upper bound on visited JSON/YAML nodes during conversion (alias / recursion bomb guard).
  final int maxNodes;
}

/// Thrown when input exceeds [ImportLimits]; the message is user-facing and suggests how to split.
class ImportLimitException implements Exception {
  ImportLimitException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Thrown when the input is not a supported format or is malformed; the message is user-facing.
class ImportFormatException implements Exception {
  ImportFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ImportCancelledException implements Exception {
  @override
  String toString() => 'Import cancelled';
}

/// Cooperative cancellation flag checked by importers between items.
class ImportCancel {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
  void check() {
    if (_cancelled) throw ImportCancelledException();
  }
}

/// A converted collection, not yet persisted. Folder/request ids are fresh UUIDs; parent links use them.
class ImportedCollection {
  ImportedCollection({required this.collection, List<ApiFolder>? folders, List<ApiRequest>? requests, List<ImportWarning>? warnings})
      : folders = folders ?? [],
        requests = requests ?? [],
        warnings = warnings ?? [];

  final ApiCollection collection;
  final List<ApiFolder> folders;
  final List<ApiRequest> requests;
  final List<ImportWarning> warnings;

  int get unsupportedAuthCount {
    var n = 0;
    if (collection.auth != null && !collection.auth!.isSupported) n++;
    for (final f in folders) {
      if (f.auth != null && !f.auth!.isSupported) n++;
    }
    for (final r in requests) {
      if (r.auth != null && !r.auth!.isSupported) n++;
    }
    return n;
  }

  int get scriptCount {
    var n = collection.events.where((e) => e.hasCode).length;
    for (final f in folders) {
      n += f.events.where((e) => e.hasCode).length;
    }
    for (final r in requests) {
      n += r.events.where((e) => e.hasCode).length;
    }
    return n;
  }

  /// Every script source with a human location (for the compatibility report).
  List<(String where, ApiEvent event)> get scripts => [
        for (final e in collection.events.where((e) => e.hasCode)) (collection.name, e),
        for (final f in folders)
          for (final e in f.events.where((e) => e.hasCode)) (f.name, e),
        for (final r in requests)
          for (final e in r.events.where((e) => e.hasCode)) (r.name, e),
      ];

  int get missingSecretCount => collection.variables.where((v) => v.secretMissing).length;
}

class ImportedEnvironment {
  ImportedEnvironment({required this.environment, List<ImportWarning>? warnings}) : warnings = warnings ?? [];
  final ApiEnvironment environment;
  final List<ImportWarning> warnings;

  int get missingSecretCount => environment.variables.where((v) => v.secretMissing).length;
  int get disabledCount => environment.variables.where((v) => !v.enabled).length;
}
