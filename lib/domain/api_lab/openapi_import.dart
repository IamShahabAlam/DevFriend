/// OpenAPI 3.0/3.1 and Swagger 2.0 conversion into a DevFriend collection (spec §9.4 "OpenAPI"). Pure Dart.
///
/// Local snapshot only: no remote `$ref` is fetched, YAML is loaded with the safe core schema (custom
/// tags are rejected), `$ref` resolution has cycle and depth guards and the number of visited nodes is
/// bounded. One request per operation, grouped by first tag. No response examples are invented.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:yaml/yaml.dart';

import 'import_types.dart';
import 'model.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Parsing

/// Parses OpenAPI/Swagger text (JSON first, then safe YAML) into plain JSON maps.
Map<String, dynamic> parseOpenApiText(String text, {ImportLimits limits = const ImportLimits()}) {
  if (utf8.encode(text).length > limits.maxInputBytes) {
    throw ImportLimitException(
      'The specification is larger than ${limits.maxInputBytes ~/ (1024 * 1024)} MB. Split it into smaller files.',
    );
  }
  final t = text.trimLeft().replaceFirst('﻿', '');
  if (t.isEmpty) throw ImportFormatException('The file is empty.');
  if (t.startsWith('{') || t.startsWith('[')) {
    try {
      final v = jsonDecode(t);
      if (v is! Map) throw ImportFormatException('The JSON document is not an object.');
      return jsonMap(v);
    } on FormatException catch (e) {
      throw ImportFormatException('Invalid JSON: ${e.message}');
    }
  }
  dynamic doc;
  try {
    doc = loadYaml(t);
  } on YamlException catch (e) {
    final msg = e.message;
    if (msg.contains('tag')) {
      throw ImportFormatException(
        'Unsupported YAML tag (${msg.replaceAll(RegExp(r'\.$'), '')}). Only the core schema is accepted; custom tags are rejected for safety.',
      );
    }
    throw ImportFormatException('Invalid YAML: $msg${e.span != null ? ' (line ${e.span!.start.line + 1})' : ''}');
  } catch (e) {
    throw ImportFormatException('Invalid YAML: $e');
  }
  if (doc is! YamlMap) throw ImportFormatException('The YAML document is not a mapping.');
  var nodes = 0;
  dynamic conv(dynamic n, int depth) {
    if (++nodes > limits.maxNodes) {
      throw ImportLimitException(
        'The specification expands to more than ${limits.maxNodes} nodes (YAML aliases or size). Split it into smaller files.',
      );
    }
    if (depth > 256) throw ImportLimitException('The specification is nested too deeply.');
    if (n is YamlMap) return <String, dynamic>{for (final e in n.entries) e.key.toString(): conv(e.value, depth + 1)};
    if (n is YamlList) return [for (final x in n) conv(x, depth + 1)];
    if (n is YamlScalar) return n.value;
    return n;
  }

  return conv(doc, 0) as Map<String, dynamic>;
}

// ─────────────────────────────────────────────────────────────────────────────
// Conversion

const _methods = ['get', 'put', 'post', 'delete', 'options', 'head', 'patch', 'trace'];

/// Converts a parsed OpenAPI 3.0/3.1 or Swagger 2.0 document. Throws [ImportFormatException] when [doc] is
/// not an OpenAPI/Swagger document, [ImportLimitException] when budgets are exceeded and
/// [ImportCancelledException] when [cancel] fires.
ImportedCollection convertOpenApi(
  Map<String, dynamic> doc, {
  ImportLimits limits = const ImportLimits(),
  ImportCancel? cancel,
  String? fileName,
}) => _OpenApiConverter(doc, limits, cancel, fileName).convert();

class _OpenApiConverter {
  _OpenApiConverter(this.doc, this.limits, this.cancel, this.fileName);

  final Map<String, dynamic> doc;
  final ImportLimits limits;
  final ImportCancel? cancel;
  final String? fileName;
  final List<ImportWarning> _warnings = [];
  final Set<String> _warned = {};
  int _nodes = 0;
  late final bool swagger;
  late final String format;

  void warn(String msg, {ImportSeverity severity = ImportSeverity.warning, String? where}) {
    final key = '$msg|$where';
    if (_warned.add(key)) _warnings.add(ImportWarning(msg, severity: severity, where: where));
  }

  void tick() {
    if (++_nodes > limits.maxNodes) {
      throw ImportLimitException(
        'The specification is too large to convert (more than ${limits.maxNodes} schema nodes). Split it into smaller files.',
      );
    }
  }

  // ── $ref ────────────────────────────────────────────────────────────────

  /// Follows `$ref` chains. Returns null for unresolvable/remote/cyclic references (with a warning).
  dynamic deref(dynamic node, {String? where}) {
    var cur = node;
    final seen = <String>{};
    var depth = 0;
    while (cur is Map && cur[r'$ref'] is String) {
      final ref = cur[r'$ref'] as String;
      if (!ref.startsWith('#')) {
        warn('External reference "$ref" is not fetched (local snapshot only); a placeholder was used.', where: where);
        return null;
      }
      if (!seen.add(ref) || ++depth > limits.maxRefDepth) {
        warn('Circular or too deep reference "$ref" was not expanded.', where: where);
        return null;
      }
      final target = pointer(ref);
      if (target == null) {
        warn('Reference "$ref" was not found in the document.', where: where);
        return null;
      }
      cur = target;
    }
    return cur;
  }

  dynamic pointer(String ref) {
    if (ref == '#') return doc;
    if (!ref.startsWith('#/')) return null;
    dynamic cur = doc;
    for (final raw in ref.substring(2).split('/')) {
      var seg = raw.replaceAll('~1', '/').replaceAll('~0', '~');
      try {
        seg = Uri.decodeComponent(seg);
      } catch (_) {}
      if (cur is Map && cur.containsKey(seg)) {
        cur = cur[seg];
      } else if (cur is List && int.tryParse(seg) != null && int.parse(seg) < cur.length) {
        cur = cur[int.parse(seg)];
      } else {
        return null;
      }
    }
    return cur;
  }

  Map<String, dynamic> asMap(dynamic v) => v is Map ? jsonMap(v) : <String, dynamic>{};
  List<dynamic> asList(dynamic v) => v is List ? v : const [];

  // ── entry ───────────────────────────────────────────────────────────────

  ImportedCollection convert() {
    final oa = doc['openapi'];
    final sw = doc['swagger'];
    if (oa is String && oa.startsWith('3.')) {
      swagger = false;
      if (oa.startsWith('3.1')) {
        format = 'openapi-3.1';
      } else {
        format = 'openapi-3.0';
        if (!oa.startsWith('3.0')) {
          warn('OpenAPI $oa is newer than 3.1; converted with 3.1 rules.', severity: ImportSeverity.info);
        }
      }
    } else if (sw != null && sw.toString().startsWith('2')) {
      swagger = true;
      format = 'swagger-2.0';
    } else if (oa != null) {
      throw ImportFormatException('OpenAPI version "$oa" is not supported (3.0, 3.1 or Swagger 2.0).');
    } else {
      throw ImportFormatException('This is not an OpenAPI or Swagger document (no "openapi" or "swagger" field).');
    }

    final info = asMap(doc['info']);
    final title = str(info['title']).trim();
    final collection = ApiCollection(
      name: title.isNotEmpty ? title : (fileName ?? 'Imported API'),
      description: str(info['description']),
      sourceFormat: format,
      contentHash: sha256.convert(utf8.encode(jsonEncode(doc))).toString(),
      infoExtra: {
        if (info['version'] != null) 'version': str(info['version']),
        if (swagger) 'swagger': str(doc['swagger']) else 'openapi': str(doc['openapi']),
      },
    );
    collection.variables.add(
      VariableEntry(key: 'baseUrl', value: baseUrl(), description: 'Server URL from the specification'),
    );

    if (doc['webhooks'] is Map && (doc['webhooks'] as Map).isNotEmpty) {
      warn('Webhooks are not converted (DevFriend sends requests, it does not receive them).');
    }
    if (doc['paths'] is! Map || (doc['paths'] as Map).isEmpty) warn('The specification has no paths.');

    final schemes = asMap(swagger ? doc['securityDefinitions'] : asMap(doc['components'])['securitySchemes']);
    final rootSecurity = doc['security'];
    if (rootSecurity is List) {
      final auth = authFor(rootSecurity, schemes, collection.name);
      if (auth != null && auth.type != AuthTypes.noauth) collection.auth = auth;
    }

    // Tag folders in declared order, then order of first appearance.
    final folders = <String, ApiFolder>{};
    final tagDescriptions = <String, String>{};
    final tagOrder = <String>[];
    for (final t in asList(doc['tags'])) {
      final m = asMap(t);
      final n = str(m['name']);
      if (n.isEmpty) continue;
      tagOrder.add(n);
      tagDescriptions[n] = str(m['description']);
    }

    final requests = <ApiRequest>[];
    final rootRequests = <ApiRequest>[];
    final byTag = <String, List<ApiRequest>>{};
    final paths = asMap(doc['paths']);
    for (final pe in paths.entries) {
      final item = asMap(deref(pe.value, where: pe.key));
      final pathParams = asList(item['parameters']);
      for (final m in _methods) {
        if (item[m] is! Map) continue;
        cancel?.check();
        if (requests.length >= limits.maxRequests) {
          throw ImportLimitException(
            'The specification has more than ${limits.maxRequests} operations. Split it into smaller files.',
          );
        }
        final op = asMap(item[m]);
        final r = operation(pe.key, m.toUpperCase(), op, pathParams, schemes, rootSecurity, collection);
        requests.add(r);
        final tags = asList(op['tags']).map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
        if (tags.isEmpty) {
          rootRequests.add(r);
        } else {
          final tag = tags.first;
          if (!tagOrder.contains(tag)) tagOrder.add(tag);
          byTag.putIfAbsent(tag, () => []).add(r);
          if (tags.length > 1) {
            warn('Operations with several tags are placed in their first tag folder.', severity: ImportSeverity.info);
          }
        }
      }
    }

    var order = 0.0;
    for (final tag in tagOrder) {
      final list = byTag[tag];
      if (list == null || list.isEmpty) continue;
      final f = ApiFolder(
        collectionId: collection.id,
        name: tag,
        description: tagDescriptions[tag] ?? '',
        order: order++,
      );
      folders[tag] = f;
      var o = 0.0;
      for (final r in list) {
        r
          ..collectionId = collection.id
          ..folderId = f.id
          ..order = o++;
      }
    }
    for (final r in rootRequests) {
      r
        ..collectionId = collection.id
        ..folderId = null
        ..order = order++;
    }

    return ImportedCollection(
      collection: collection,
      folders: folders.values.toList(),
      requests: requests,
      warnings: _warnings,
    );
  }

  String baseUrl() {
    if (swagger) {
      final host = str(doc['host']);
      final basePath = str(doc['basePath']);
      final schemes = asList(doc['schemes']).map((e) => e.toString()).toList();
      if (host.isEmpty) {
        warn('No host in the specification: set {{baseUrl}} in the collection variables.');
        return _trimSlash(basePath);
      }
      final scheme = schemes.contains('https') ? 'https' : (schemes.isNotEmpty ? schemes.first : 'https');
      return _trimSlash('$scheme://$host$basePath');
    }
    final servers = asList(doc['servers']);
    if (servers.isEmpty) {
      warn('No server URL in the specification: set {{baseUrl}} in the collection variables.');
      return '';
    }
    final s = asMap(servers.first);
    var url = str(s['url']);
    final vars = asMap(s['variables']);
    url = url.replaceAllMapped(RegExp(r'\{([^{}]+)\}'), (m) {
      final v = asMap(vars[m.group(1)]);
      return v['default'] != null ? str(v['default']) : '{{${m.group(1)}}}';
    });
    if (servers.length > 1) {
      warn('The first of ${servers.length} servers was used for {{baseUrl}}.', severity: ImportSeverity.info);
    }
    if (url.startsWith('/') || url.isEmpty) warn('The server URL "$url" is relative: set the host in {{baseUrl}}.');
    return _trimSlash(url);
  }

  String _trimSlash(String s) => s.endsWith('/') ? s.substring(0, s.length - 1) : s;

  // ── operation ───────────────────────────────────────────────────────────

  ApiRequest operation(
    String path,
    String method,
    Map<String, dynamic> op,
    List<dynamic> pathParams,
    Map<String, dynamic> schemes,
    dynamic rootSecurity,
    ApiCollection collection,
  ) {
    final where = '$method $path';
    final summary = str(op['summary']).trim();
    final opId = str(op['operationId']).trim();
    final r = ApiRequest(
      name: summary.isNotEmpty ? summary : (opId.isNotEmpty ? opId : where),
      description: str(op['description']),
      method: method,
      sourceId: opId.isEmpty ? null : opId,
    );
    if (op['deprecated'] == true) r.itemExtra['deprecated'] = true;
    if (op['callbacks'] is Map && (op['callbacks'] as Map).isNotEmpty) {
      warn('Callbacks are not converted.', where: where);
    }
    for (final resp in asMap(op['responses']).values) {
      if (asMap(deref(resp, where: where))['links'] is Map) warn('Response links are not converted.', where: where);
    }

    final urlPath = path.replaceAllMapped(RegExp(r'\{([^{}]+)\}'), (m) => ':${m.group(1)}');
    r.setRawUrl('{{baseUrl}}$urlPath');

    // Merge path-level and operation-level parameters (operation wins by name+in).
    final params = <String, Map<String, dynamic>>{};
    for (final p in [...pathParams, ...asList(op['parameters'])]) {
      tick();
      final m = asMap(deref(p, where: where));
      if (m.isEmpty) continue;
      params['${m['in']}:${m['name']}'] = m;
    }
    final formParams = <Map<String, dynamic>>[];
    Map<String, dynamic>? bodyParam;
    for (final p in params.values) {
      final name = str(p['name']);
      final loc = str(p['in']);
      final required = p['required'] == true || loc == 'path';
      final value = paramValue(p);
      switch (loc) {
        case 'path':
          final row = r.pathVars.where((v) => v.key == name).firstOrNull;
          if (row != null) {
            row
              ..value = value ?? '{{$name}}'
              ..description = strOrNull(p['description']);
          }
        case 'query':
          r.query.add(
            KvRow(
              key: name,
              value: value ?? (required ? '{{$name}}' : ''),
              enabled: required,
              description: strOrNull(p['description']),
            ),
          );
        case 'header':
          final lower = name.toLowerCase();
          if (lower == 'content-type' || lower == 'accept' || lower == 'authorization') continue; // ignored by OpenAPI
          r.headers.add(
            KvRow(
              key: name,
              value: value ?? (required ? '{{$name}}' : ''),
              enabled: required,
              description: strOrNull(p['description']),
            ),
          );
        case 'cookie':
          warn('Cookie parameter "$name" was not converted: add it to a Cookie header if needed.', where: where);
        case 'body':
          bodyParam = p;
        case 'formData':
          formParams.add(p);
        default:
          warn('Parameter "$name" in "$loc" is not supported.', where: where);
      }
    }

    if (swagger) {
      final consumes = asList(op['consumes'] ?? doc['consumes']).map((e) => e.toString().toLowerCase()).toList();
      if (bodyParam != null) {
        final ct = consumes.firstWhere(
          (c) => c.contains('json'),
          orElse: () => consumes.isEmpty ? 'application/json' : consumes.first,
        );
        final schema = bodyParam['schema'];
        final example = bodyParam['x-example'] ?? asMap(deref(schema, where: where))['example'];
        rawBody(r, ct, example, schema, where);
      } else if (formParams.isNotEmpty) {
        final multipart = consumes.any((c) => c.contains('multipart')) || formParams.any((p) => p['type'] == 'file');
        r.body.mode = multipart ? BodyMode.formdata : BodyMode.urlencoded;
        for (final p in formParams) {
          final isFile = p['type'] == 'file';
          final row = KvRow(
            key: str(p['name']),
            value: isFile ? '' : (paramValue(p) ?? ''),
            description: strOrNull(p['description']),
            enabled: true,
          );
          if (multipart) {
            row.type = isFile ? 'file' : 'text';
            r.body.formdata.add(row);
          } else {
            r.body.urlencoded.add(row);
          }
        }
      }
    } else if (op['requestBody'] != null) {
      final rb = asMap(deref(op['requestBody'], where: where));
      final content = asMap(rb['content']);
      if (content.isNotEmpty) {
        final types = content.keys.toList();
        String pick() {
          for (final t in types) {
            final l = t.toLowerCase();
            if (l == 'application/json' || l.endsWith('+json') || l.endsWith('/json')) return t;
          }
          for (final pref in ['application/x-www-form-urlencoded', 'multipart/form-data']) {
            for (final t in types) {
              if (t.toLowerCase().startsWith(pref)) return t;
            }
          }
          return types.first;
        }

        final ct = pick();
        final media = asMap(content[ct]);
        final lower = ct.toLowerCase();
        if (lower.startsWith('application/x-www-form-urlencoded') || lower.startsWith('multipart/form-data')) {
          final multipart = lower.startsWith('multipart/');
          r.body.mode = multipart ? BodyMode.formdata : BodyMode.urlencoded;
          final schema = asMap(deref(media['schema'], where: where));
          final props = asMap(mergedProperties(schema, where));
          final example = asMap(media['example'] ?? schema['example']);
          for (final e in props.entries) {
            tick();
            final ps = asMap(deref(e.value, where: where));
            final items = asMap(deref(ps['items'], where: where));
            final isFile =
                ps['format'] == 'binary' ||
                ps['format'] == 'base64' ||
                ps['contentMediaType'] != null ||
                items['format'] == 'binary';
            final v = example[e.key] ?? ps['example'] ?? ps['default'];
            final row = KvRow(
              key: e.key,
              value: isFile || v == null ? '' : _scalar(v),
              description: strOrNull(ps['description']),
            );
            if (multipart) {
              row.type = isFile ? 'file' : 'text';
              r.body.formdata.add(row);
            } else {
              r.body.urlencoded.add(row);
            }
          }
        } else {
          dynamic example = media['example'];
          if (example == null && media['examples'] is Map && (media['examples'] as Map).isNotEmpty) {
            final ex = asMap(deref((media['examples'] as Map).values.first, where: where));
            if (ex['value'] != null) {
              example = ex['value'];
            } else if (ex['externalValue'] != null) {
              warn('External example "${ex['externalValue']}" was not fetched.', where: where);
            }
          }
          rawBody(r, ct, example, media['schema'], where);
        }
        if (types.length > 1) {
          warn(
            'Only the "$ct" request body of ${types.length} media types was converted.',
            severity: ImportSeverity.info,
            where: where,
          );
        }
      }
    }

    // Security: absent = inherit; [] = no auth; otherwise explicit unless equal to the root default.
    final sec = op['security'];
    if (sec is List) {
      if (sec.isEmpty) {
        r.auth = ApiAuth(type: AuthTypes.noauth);
      } else if (jsonEncode(sec) != jsonEncode(rootSecurity)) {
        r.auth = authFor(sec, schemes, where);
      }
    }
    return r;
  }

  void rawBody(ApiRequest r, String contentType, dynamic example, dynamic schema, String where) {
    final lower = contentType.toLowerCase();
    final isJson = lower.contains('json');
    r.body.mode = BodyMode.raw;
    if (!r.headers.any((h) => h.key.toLowerCase() == 'content-type')) {
      r.headers.add(KvRow(key: 'Content-Type', value: contentType));
    }
    if (isJson) {
      r.body.language = 'json';
      final value = example ?? sample(schema, 0, <String>{}, where);
      r.body.raw = value == null ? '' : const JsonEncoder.withIndent('  ').convert(value);
    } else {
      r.body.language = lower.contains('xml')
          ? 'xml'
          : lower.contains('html')
          ? 'html'
          : 'text';
      if (example != null) {
        r.body.raw = example is String ? example : jsonEncode(example);
      } else {
        r.body.raw = '';
        warn(
          lower.contains('xml')
              ? 'XML request bodies are not generated from schemas; the body was left empty.'
              : 'No example for the "$contentType" body; it was left empty.',
          where: where,
        );
      }
    }
  }

  String? paramValue(Map<String, dynamic> p) {
    final schema = asMap(deref(p['schema']));
    dynamic v = p['example'] ?? schema['example'] ?? p['x-example'] ?? schema['default'] ?? p['default'];
    if (v == null && p['examples'] is Map && (p['examples'] as Map).isNotEmpty) {
      v = asMap(deref((p['examples'] as Map).values.first))['value'];
    }
    if (v == null) {
      final en = asList(schema['enum'] ?? p['enum']);
      if (en.isNotEmpty) v = en.first;
    }
    return v == null ? null : _scalar(v);
  }

  String _scalar(dynamic v) => v is String ? v : (v is Map || v is List ? jsonEncode(v) : v.toString());

  // ── schema samples ──────────────────────────────────────────────────────

  Map<String, dynamic> mergedProperties(Map<String, dynamic> schema, String where) {
    final out = <String, dynamic>{...asMap(schema['properties'])};
    for (final part in asList(schema['allOf'])) {
      final s = asMap(deref(part, where: where));
      out.addAll(mergedProperties(s, where));
    }
    return out;
  }

  /// Placeholder sample from a schema (types become `<string>`-style placeholders, never invented data).
  dynamic sample(dynamic schemaNode, int depth, Set<String> stack, String where) {
    tick();
    if (schemaNode is! Map) return null;
    if (depth > limits.maxRefDepth) {
      warn('Schema nesting deeper than ${limits.maxRefDepth} levels was truncated.', where: where);
      return null;
    }
    final ref = schemaNode[r'$ref'];
    if (ref is String) {
      if (stack.contains(ref)) {
        warn('Recursive schema "$ref" was truncated in the generated body.', where: where);
        return null;
      }
      final target = deref(schemaNode, where: where);
      return sample(target, depth + 1, {...stack, ref}, where);
    }
    final s = jsonMap(schemaNode);
    if (s['discriminator'] != null) {
      warn('Schema discriminators are not interpreted; the first variant was used.', where: where);
    }
    if (s.containsKey('example')) return s['example'];
    if (s['examples'] is List && (s['examples'] as List).isNotEmpty) return (s['examples'] as List).first;
    if (s.containsKey('default')) return s['default'];
    if (s.containsKey('const')) return s['const'];
    if (s['enum'] is List && (s['enum'] as List).isNotEmpty) return (s['enum'] as List).first;
    if (s['allOf'] is List) {
      final merged = <String, dynamic>{};
      for (final part in s['allOf'] as List) {
        final v = sample(part, depth + 1, stack, where);
        if (v is Map) merged.addAll(jsonMap(v));
      }
      final own = sampleObject(s, depth, stack, where);
      merged.addAll(own);
      return merged;
    }
    for (final k in ['oneOf', 'anyOf']) {
      if (s[k] is List && (s[k] as List).isNotEmpty) {
        if ((s[k] as List).length > 1) {
          warn(
            '"$k" schemas: the first alternative was used for the body.',
            severity: ImportSeverity.info,
            where: where,
          );
        }
        return sample((s[k] as List).first, depth + 1, stack, where);
      }
    }
    var type = s['type'];
    if (type is List) type = type.firstWhere((t) => t != 'null', orElse: () => 'null');
    if (type == null && s['properties'] != null) type = 'object';
    if (type == null && s['items'] != null) type = 'array';
    switch (type) {
      case 'object':
        return sampleObject(s, depth, stack, where);
      case 'array':
        final item = sample(s['items'], depth + 1, stack, where);
        return item == null ? [] : [item];
      case 'string':
        final f = str(s['format']);
        return f.isEmpty ? '<string>' : '<$f>';
      case 'integer':
      case 'number':
        return 0;
      case 'boolean':
        return false;
      case 'null':
        return null;
      default:
        return null;
    }
  }

  Map<String, dynamic> sampleObject(Map<String, dynamic> s, int depth, Set<String> stack, String where) {
    final out = <String, dynamic>{};
    for (final e in asMap(s['properties']).entries) {
      final ps = e.value;
      if (ps is Map && ps['readOnly'] == true) continue; // not sent in requests
      out[e.key] = sample(ps, depth + 1, stack, where);
    }
    return out;
  }

  // ── security ────────────────────────────────────────────────────────────

  ApiAuth? authFor(List<dynamic> requirements, Map<String, dynamic> schemes, String where) {
    if (requirements.isEmpty) return ApiAuth(type: AuthTypes.noauth);
    final first = asMap(requirements.first);
    if (first.isEmpty) return ApiAuth(type: AuthTypes.noauth); // `{}` = optional security
    if (requirements.length > 1) {
      warn(
        'Several alternative security requirements: the first one was used.',
        severity: ImportSeverity.info,
        where: where,
      );
    }
    if (first.length > 1) {
      warn(
        'Combined security schemes (${first.keys.join(' + ')}): only "${first.keys.first}" is applied; add the others manually.',
        where: where,
      );
    }
    final name = first.keys.first;
    final scopes = asList(first[name]).map((e) => e.toString()).toList();
    final scheme = asMap(deref(schemes[name], where: where));
    if (scheme.isEmpty) {
      warn('Security scheme "$name" is not defined.', where: where);
      return null;
    }
    final type = str(scheme['type']);
    switch (type) {
      case 'basic':
        return ApiAuth(type: AuthTypes.basic, values: {'username': '{{username}}', 'password': '{{password}}'});
      case 'http':
        final s = str(scheme['scheme']).toLowerCase();
        if (s == 'basic') {
          return ApiAuth(type: AuthTypes.basic, values: {'username': '{{username}}', 'password': '{{password}}'});
        }
        if (s == 'bearer') return ApiAuth(type: AuthTypes.bearer, values: {'token': '{{bearerToken}}'});
        warn('HTTP "$s" authentication is not supported; it is preserved but not applied.', where: where);
        return ApiAuth(type: s.isEmpty ? 'http' : s, extra: {'openapiScheme': scheme});
      case 'apiKey':
        final loc = str(scheme['in']);
        if (loc == 'cookie') {
          warn(
            'API key in a cookie ("${scheme['name']}") is not supported as auth: add a Cookie header manually.',
            where: where,
          );
          return null;
        }
        return ApiAuth(
          type: AuthTypes.apikey,
          values: {'key': str(scheme['name']), 'value': '{{apiKey}}', 'in': loc == 'query' ? 'query' : 'header'},
        );
      case 'oauth2':
        return oauth2(scheme, scopes, where);
      case 'openIdConnect':
        warn(
          'OpenID Connect discovery is not supported; the scheme is preserved but not applied. Configure OAuth 2.0 manually.',
          where: where,
        );
        return ApiAuth(type: 'openidconnect', values: {'openIdConnectUrl': str(scheme['openIdConnectUrl'])});
      default:
        warn('Security scheme type "$type" is not supported.', where: where);
        return ApiAuth(type: type.isEmpty ? 'unknown' : type, extra: {'openapiScheme': scheme});
    }
  }

  ApiAuth oauth2(Map<String, dynamic> scheme, List<String> scopes, String where) {
    final values = <String, String>{'clientId': '{{clientId}}', 'addTokenTo': 'header'};
    String grant;
    Map<String, dynamic> flow;
    if (swagger) {
      final f = str(scheme['flow']);
      flow = scheme;
      grant = switch (f) {
        'application' => 'client_credentials',
        'accessCode' => 'authorization_code_with_pkce',
        'password' => 'password_credentials',
        'implicit' => 'implicit',
        _ => f,
      };
    } else {
      final flows = asMap(scheme['flows']);
      if (flows['clientCredentials'] is Map) {
        flow = asMap(flows['clientCredentials']);
        grant = 'client_credentials';
      } else if (flows['authorizationCode'] is Map) {
        flow = asMap(flows['authorizationCode']);
        grant = 'authorization_code_with_pkce';
      } else if (flows['password'] is Map) {
        flow = asMap(flows['password']);
        grant = 'password_credentials';
      } else if (flows['implicit'] is Map) {
        flow = asMap(flows['implicit']);
        grant = 'implicit';
      } else {
        flow = {};
        grant = '';
      }
      if (flows.length > 1) {
        warn('Several OAuth 2.0 flows are defined: "$grant" was used.', severity: ImportSeverity.info, where: where);
      }
    }
    values['grant_type'] = grant;
    if (grant == 'client_credentials') values['clientSecret'] = '{{clientSecret}}';
    if (grant == 'authorization_code_with_pkce') values['challengeAlgorithm'] = 'S256';
    final authUrl = str(flow['authorizationUrl']);
    final tokenUrl = str(flow['tokenUrl']);
    if (authUrl.isNotEmpty) values['authUrl'] = authUrl;
    if (tokenUrl.isNotEmpty) values['accessTokenUrl'] = tokenUrl;
    final refresh = str(flow['refreshUrl']);
    if (refresh.isNotEmpty) values['refreshTokenUrl'] = refresh;
    final sc = scopes.isNotEmpty ? scopes : asMap(flow['scopes']).keys.toList();
    if (sc.isNotEmpty) values['scope'] = sc.join(' ');
    if (grant != 'client_credentials' && grant != 'authorization_code_with_pkce') {
      warn(
        'OAuth 2.0 "$grant" grant is preserved but cannot be executed; use client credentials or authorization code with PKCE.',
        where: where,
      );
    }
    return ApiAuth(type: AuthTypes.oauth2, values: values);
  }
}
