import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/features/api_lab/logic/import_types.dart';
import 'package:devfriend/features/api_lab/logic/model.dart';
import 'package:devfriend/features/api_lab/logic/openapi_import.dart';

String _fixture(String name) => File('test/features/api_lab/fixtures/openapi/$name').readAsStringSync();

ImportedCollection _convert(String name) => convertOpenApi(parseOpenApiText(_fixture(name)), fileName: name);

ApiRequest _req(ImportedCollection c, String name) => c.requests.firstWhere((r) => r.name == name);

bool _warned(ImportedCollection c, String fragment) => c.warnings.any((w) => w.message.contains(fragment));

void main() {
  group('OpenAPI 3.0 JSON', () {
    late ImportedCollection c;
    setUp(() => c = _convert('library_api_3_0.json'));

    test('collection metadata, baseUrl from first server with variable defaults', () {
      expect(c.collection.name, 'Northwind Library API');
      expect(c.collection.sourceFormat, 'openapi-3.0');
      expect(c.collection.contentHash, isNotNull);
      final base = c.collection.variables.single;
      expect(base.key, 'baseUrl');
      expect(base.value, 'https://eu.library.example.test/v2');
      expect(c.requests, hasLength(7));
    });

    test('folders follow the declared tag order; untagged operations stay at the root', () {
      expect(c.folders.map((f) => f.name), ['Members', 'Books']);
      expect(c.folders.first.description, 'Library members');
      final health = _req(c, 'Health check');
      expect(health.folderId, isNull);
      final books = c.folders.firstWhere((f) => f.name == 'Books');
      expect(c.requests.where((r) => r.folderId == books.id).map((r) => r.name), [
        'List books',
        'createBook',
        'Get a book',
        'deleteBook',
      ]);
      for (final r in c.requests) {
        expect(r.collectionId, c.collection.id);
      }
    });

    test('query and header params: required enabled with placeholder, optional disabled, ignored headers skipped', () {
      final r = _req(c, 'List books');
      expect(r.method, 'GET');
      expect(r.url, '{{baseUrl}}/books');
      expect(r.sourceId, 'listBooks');
      final page = r.query.firstWhere((q) => q.key == 'page');
      expect(page.value, '1');
      expect(page.enabled, isFalse);
      final q = r.query.firstWhere((q) => q.key == 'q');
      expect(q.value, '{{q}}');
      expect(q.enabled, isTrue);
      expect(r.headers.map((h) => h.key), ['X-Request-Id']);
      expect(r.headers.single.enabled, isFalse);
    });

    test('path parameters become :vars with example values, including path-level \$ref params', () {
      final r = _req(c, 'Get a book');
      expect(r.url, '{{baseUrl}}/books/:bookId');
      expect(r.pathVars.single.key, 'bookId');
      expect(r.pathVars.single.value, 'bk-42');
      final upload = _req(c, 'Upload avatar');
      expect(upload.pathVars.single.value, 'm-1001');
    });

    test('JSON body generated from a \$ref schema with placeholders; readOnly skipped', () {
      final r = _req(c, 'createBook');
      expect(r.body.mode, BodyMode.raw);
      expect(r.body.language, 'json');
      final body = jsonDecode(r.body.raw) as Map<String, dynamic>;
      expect(body.containsKey('id'), isFalse);
      expect(body['title'], 'The Quiet Harbour');
      expect(body['pages'], 0);
      expect(body['available'], false);
      expect(body['genre'], 'fiction');
      expect(body['authors'], [
        {'name': '<string>', 'born': '<date>'},
      ]);
      expect(r.headers.any((h) => h.key == 'Content-Type' && h.value == 'application/json'), isTrue);
    });

    test('multipart and urlencoded bodies', () {
      final up = _req(c, 'Upload avatar');
      expect(up.body.mode, BodyMode.formdata);
      final image = up.body.formdata.firstWhere((f) => f.key == 'image');
      expect(image.type, 'file');
      expect(image.src, isNull);
      expect(up.body.formdata.firstWhere((f) => f.key == 'caption').value, 'Profile photo');
      final login = _req(c, 'Log in');
      expect(login.body.mode, BodyMode.urlencoded);
      expect(login.body.urlencoded.map((r) => r.key), ['username', 'remember']);
      expect(login.body.urlencoded.last.value, 'false');
    });

    test('security: root bearer on the collection, operation override, security [] = no auth, absent = inherit', () {
      expect(c.collection.auth!.type, AuthTypes.bearer);
      expect(c.collection.auth!.values['token'], '{{bearerToken}}');
      expect(_req(c, 'List books').auth, isNull);
      final create = _req(c, 'createBook').auth!;
      expect(create.type, AuthTypes.apikey);
      expect(create.values, {'key': 'X-Library-Key', 'value': '{{apiKey}}', 'in': 'header'});
      expect(_req(c, 'Get a book').auth!.type, AuthTypes.noauth);
    });

    test('unsupported features are reported, not hidden', () {
      expect(_warned(c, 'Callbacks are not converted'), isTrue);
      expect(_warned(c, 'Cookie parameter "session"'), isTrue);
      expect(_warned(c, 'first of 2 servers'), isTrue);
    });

    test('no response examples are invented', () {
      for (final r in c.requests) {
        expect(r.examples, isEmpty);
      }
    });
  });

  group('OpenAPI 3.1 YAML', () {
    late ImportedCollection c;
    setUp(() => c = _convert('events_api_3_1.yaml'));

    test('parses safe YAML, trims trailing slash, oauth2 client credentials', () {
      expect(c.collection.sourceFormat, 'openapi-3.1');
      expect(c.collection.variables.single.value, 'https://events.example.test/api');
      final auth = c.collection.auth!;
      expect(auth.type, AuthTypes.oauth2);
      expect(auth.values['grant_type'], 'client_credentials');
      expect(auth.values['accessTokenUrl'], 'https://auth.example.test/oauth/token');
      expect(auth.values['scope'], 'events.read');
      expect(auth.values['clientSecret'], '{{clientSecret}}');
      expect(_warned(c, 'Webhooks are not converted'), isTrue);
    });

    test('examples map and type arrays', () {
      final search = _req(c, 'searchEvents');
      expect(search.query.single.value, '2025-03-01T00:00:00Z');
      final create = _req(c, 'Create event');
      expect(jsonDecode(create.body.raw), {'name': 'Harbour concert', 'capacity': 300});
      expect(_warned(c, 'Only the "application/json" request body of 2'), isTrue);
      final note = _req(c, 'Add note (text)');
      expect(note.body.language, 'text');
      expect(note.body.raw, 'Bring ear protection!');
      expect(note.pathVars.single.value, '{{id}}');
    });
  });

  group('Swagger 2.0', () {
    late ImportedCollection c;
    setUp(() => c = _convert('warehouse_swagger_2_0.json'));

    test('scheme/host/basePath, body param, formData file, basic and oauth2 application flow', () {
      expect(c.collection.sourceFormat, 'swagger-2.0');
      expect(c.collection.variables.single.value, 'https://stock.example.test/api');
      expect(c.collection.auth!.type, AuthTypes.basic);
      expect(c.collection.auth!.values, {'username': '{{username}}', 'password': '{{password}}'});

      final upd = _req(c, 'updateItem');
      expect(upd.method, 'PUT');
      expect(upd.pathVars.single.value, 'SKU-778');
      expect(jsonDecode(upd.body.raw), {'sku': '<string>', 'quantity': 12});
      expect(upd.auth!.type, AuthTypes.oauth2);
      expect(upd.auth!.values['grant_type'], 'client_credentials');
      expect(upd.auth!.values['scope'], 'stock:write');

      final photo = _req(c, 'Upload photo');
      expect(photo.body.mode, BodyMode.formdata);
      expect(photo.body.formdata.map((f) => '${f.key}:${f.type}:${f.value}'), ['file:file:', 'note:text:front']);

      final list = _req(c, 'listItems');
      expect(list.folderId, isNull);
      expect(list.query.single.value, '25');
    });
  });

  group('guards and errors', () {
    test('cyclic schemas and request body ref loops are truncated with warnings; remote refs are not fetched', () {
      final c = _convert('cyclic_refs.json');
      final node = jsonDecode(_req(c, 'Create node').body.raw) as Map<String, dynamic>;
      expect(node['name'], '<string>');
      expect(node['children'], isA<List<dynamic>>());
      expect(_warned(c, 'Recursive schema'), isTrue);
      expect(_warned(c, 'Circular or too deep reference'), isTrue);
      expect(_req(c, 'Loop').body.mode, BodyMode.none);
      expect(_warned(c, 'External reference "https://schemas.example.test/thing.json" is not fetched'), isTrue);
    });

    test('custom YAML tags are rejected', () {
      expect(
        () => parseOpenApiText(_fixture('custom_tag.yaml')),
        throwsA(isA<ImportFormatException>().having((e) => e.message, 'message', contains('tag'))),
      );
    });

    test('invalid YAML and JSON give a format error', () {
      expect(() => parseOpenApiText(_fixture('invalid.yaml')), throwsA(isA<ImportFormatException>()));
      expect(() => parseOpenApiText('{"openapi": '), throwsA(isA<ImportFormatException>()));
      expect(() => parseOpenApiText(''), throwsA(isA<ImportFormatException>()));
    });

    test('non-OpenAPI documents are rejected', () {
      expect(
        () => convertOpenApi({
          'info': {'title': 'x'},
        }),
        throwsA(isA<ImportFormatException>()),
      );
      expect(() => convertOpenApi({'openapi': '2.5'}), throwsA(isA<ImportFormatException>()));
    });

    test('YAML alias expansion is bounded by maxNodes', () {
      final yaml = StringBuffer(
        'openapi: 3.0.0\ninfo: {title: bomb, version: "1"}\na: &a [x, x, x, x, x, x, x, x, x, x]\n',
      );
      var prev = 'a';
      for (var i = 0; i < 8; i++) {
        final n = 'l$i';
        yaml.writeln('$n: &$n [*$prev, *$prev, *$prev, *$prev, *$prev, *$prev, *$prev, *$prev, *$prev, *$prev]');
        prev = n;
      }
      yaml.writeln('paths: {}');
      expect(
        () => parseOpenApiText(yaml.toString(), limits: const ImportLimits(maxNodes: 100000)),
        throwsA(isA<ImportLimitException>()),
      );
    });

    test('maxRequests and cancellation are enforced', () {
      final doc = parseOpenApiText(_fixture('library_api_3_0.json'));
      expect(
        () => convertOpenApi(doc, limits: const ImportLimits(maxRequests: 3)),
        throwsA(isA<ImportLimitException>()),
      );
      final cancel = ImportCancel()..cancel();
      expect(() => convertOpenApi(doc, cancel: cancel), throwsA(isA<ImportCancelledException>()));
    });

    test('input size limit', () {
      expect(
        () => parseOpenApiText('{"openapi":"3.0.0"}', limits: const ImportLimits(maxInputBytes: 5)),
        throwsA(isA<ImportLimitException>()),
      );
    });
  });
}
