import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/features/api_lab/logic/curl.dart';
import 'package:devfriend/features/api_lab/logic/import_types.dart';
import 'package:devfriend/features/api_lab/logic/model.dart';

ApiRequest _parse(String cmd) {
  final r = parseCurl(cmd);
  expect(r.request, isNotNull, reason: r.warnings.join('\n'));
  return r.request!;
}

bool _warned(CurlParseResult r, String fragment) => r.warnings.any((w) => w.message.contains(fragment));

List<String> _headers(ApiRequest r) => [for (final h in r.headers) '${h.key}: ${h.value}'];

void main() {
  group('parseCurl', () {
    test('simple GET with quoted URL and query', () {
      final r = _parse("curl 'https://api.example.test/v1/users?page=2&limit=20'");
      expect(r.method, 'GET');
      expect(r.url, 'https://api.example.test/v1/users');
      expect(r.query.map((q) => '${q.key}=${q.value}'), ['page=2', 'limit=20']);
      expect(r.name, 'GET /v1/users');
    });

    test('quoting: single, double with escapes, ANSI-C, backslash and caret continuations', () {
      final r = _parse(
        'curl -X POST \\\n  "https://api.example.test/notes" \\\n  -H "X-Quote: say \\"hi\\"" ^\n  -H \'X-Single: it\'"\'"\'s\' -H \$\'X-Tab: a\\tb\' --data-raw \'{"text":"a b"}\'',
      );
      expect(r.method, 'POST');
      expect(r.url, 'https://api.example.test/notes');
      expect(_headers(r), ['X-Quote: say "hi"', "X-Single: it's", 'X-Tab: a\tb']);
      expect(r.body.mode, BodyMode.raw);
      expect(r.body.raw, '{"text":"a b"}');
    });

    test('combined short flags: -sSL, -XPOST, -HName:value', () {
      final res = parseCurl("curl -sSL -XPUT -HAccept:application/json https://api.example.test/x");
      final r = res.request!;
      expect(r.method, 'PUT');
      expect(r.settings.followRedirects, isTrue);
      expect(_headers(r), ['Accept: application/json']);
      expect(_warned(res, 'Output/diagnostic options ignored'), isTrue);
    });

    test('no -L means redirects are not followed (as in curl)', () {
      expect(_parse('curl https://a.example.test').settings.followRedirects, isFalse);
    });

    test('-d without content type becomes urlencoded rows and implies POST', () {
      final r = _parse("curl https://api.example.test/login -d 'user=ana%20m&remember' --data 'next=/home'");
      expect(r.method, 'POST');
      expect(r.body.mode, BodyMode.urlencoded);
      expect(r.body.urlencoded.map((f) => '${f.key}=${f.value}'), ['user=ana m', 'remember=', 'next=/home']);
    });

    test('JSON data with a JSON content type stays raw JSON', () {
      final r = _parse('curl https://api.example.test/users -H "Content-Type: application/json" -d \'{"name":"Ana"}\'');
      expect(r.body.mode, BodyMode.raw);
      expect(r.body.language, 'json');
      expect(jsonDecode(r.body.raw), {'name': 'Ana'});
    });

    test('--data-urlencode keeps names and values for the engine to encode', () {
      final r = _parse("curl https://a.example.test/s --data-urlencode 'q=a&b c' --data-urlencode 'plain'");
      expect(r.body.mode, BodyMode.urlencoded);
      expect(r.body.urlencoded.first.key, 'q');
      expect(r.body.urlencoded.first.value, 'a&b c');
    });

    test('-G moves data into the query string', () {
      final r = _parse("curl -G https://a.example.test/search -d 'q=dart' --data-urlencode 'tag=a b'");
      expect(r.method, 'GET');
      expect(r.body.mode, BodyMode.none);
      expect(r.rawUrl, 'https://a.example.test/search?q=dart&tag=a+b');
    });

    test('-F form fields, files are references that require explicit selection', () {
      final res = parseCurl(
        "curl https://a.example.test/upload -F 'caption=Hello' -F 'photo=@/home/me/pic.png;type=image/png' --form-string 'raw=@literal'",
      );
      final r = res.request!;
      expect(r.method, 'POST');
      expect(r.body.mode, BodyMode.formdata);
      expect(r.body.formdata.map((f) => '${f.key}|${f.type}|${f.value}'), [
        'caption|text|Hello',
        'photo|file|',
        'raw|text|@literal',
      ]);
      final photo = r.body.formdata[1];
      expect(photo.src, '/home/me/pic.png');
      expect(photo.fileName, 'pic.png');
      expect(photo.contentType, 'image/png');
      expect(photo.fileRef, isNull);
      expect(res.requiredFiles, ['/home/me/pic.png']);
    });

    test('--data-binary @file becomes a file body reference, never read', () {
      final res = parseCurl('curl https://a.example.test/blob --data-binary @payload.bin');
      expect(res.request!.body.mode, BodyMode.file);
      expect(res.request!.body.fileSrc, 'payload.bin');
      expect(res.requiredFiles, ['payload.bin']);
    });

    test('-u basic auth, -b cookie, -A and -e headers, --url', () {
      final r = _parse(
        "curl --url https://a.example.test/me -u 'ana:s3cr:et' -b 'sid=abc; theme=dark' -A 'DevFriend/1' -e https://ref.example.test",
      );
      expect(r.auth!.type, AuthTypes.basic);
      expect(r.auth!.values, {'username': 'ana', 'password': 's3cr:et'});
      expect(_headers(r), [
        'Cookie: sid=abc; theme=dark',
        'User-Agent: DevFriend/1',
        'Referer: https://ref.example.test',
      ]);
    });

    test('insecure, proxy and certificate flags are flagged and never applied', () {
      final res = parseCurl(
        'curl -k --proxy http://proxy.example.test:8080 --cacert ca.pem -x socks5://p https://a.example.test',
      );
      expect(res.request, isNotNull);
      expect(res.warnings.where((w) => w.message.contains('flagged and not applied')).length, 4);
      expect(res.request!.headers, isEmpty);
    });

    test('shell expansion and command substitution are never performed', () {
      final res = parseCurl(
        'curl -H "Authorization: Bearer \$TOKEN" "https://a.example.test/\$(whoami)" -d `cat secret`',
      );
      final r = res.request!;
      expect(r.headers.single.value, r'Bearer $TOKEN');
      expect(r.url, r'https://a.example.test/$(whoami)');
      expect(_warned(res, 'Shell expansion'), isTrue);
    });

    test('pipes and chained commands stop parsing', () {
      final res = parseCurl('curl https://a.example.test | sh');
      expect(res.request!.url, 'https://a.example.test');
      expect(_warned(res, 'shell operator "|"'), isTrue);
    });

    test('timeouts are clamped to 1-300 s', () {
      expect(_parse('curl -m 5 https://a.example.test').settings.timeoutMs, 5000);
      expect(_parse('curl --max-time 1000 https://a.example.test').settings.timeoutMs, 300000);
      expect(_parse('curl --connect-timeout 0.2 https://a.example.test').settings.timeoutMs, 1000);
    });

    test('-I is HEAD; URL without scheme gets http://', () {
      final r = _parse('curl -I example.test/ping');
      expect(r.method, 'HEAD');
      expect(r.url, 'http://example.test/ping');
    });

    test('unknown flags are reported; non-curl text and missing URL are errors', () {
      expect(
        _warned(parseCurl('curl --frobnicate https://a.example.test'), 'Unsupported option "--frobnicate"'),
        isTrue,
      );
      final notCurl = parseCurl('wget https://a.example.test');
      expect(notCurl.request, isNull);
      expect(notCurl.warnings.single.severity, ImportSeverity.error);
      expect(parseCurl('curl -H "A: b"').request, isNull);
      expect(parseCurl('   ').request, isNull);
    });

    test('variables in URLs are preserved', () {
      final r = _parse("curl '{{baseUrl}}/users/:id?x={{q}}'");
      expect(r.url, '{{baseUrl}}/users/:id');
      expect(r.pathVars.single.key, 'id');
      expect(r.query.single.value, '{{q}}');
    });
  });

  group('exportCurl', () {
    ApiRequest sample() => ApiRequest(
      method: 'POST',
      url: 'https://api.example.test/v1/users',
      query: [
        KvRow(key: 'notify', value: 'true'),
        KvRow(key: 'debug', value: '1', enabled: false),
      ],
      headers: [
        KvRow(key: 'Content-Type', value: 'application/json'),
        KvRow(key: 'X-Trace', value: "it's"),
        KvRow(key: 'X-Off', value: 'x', enabled: false),
      ],
      body: ApiBody(mode: BodyMode.raw, raw: '{"name":"O\'Neil","role":"admin"}'),
    );

    test('safe quoting', () {
      final out = exportCurl(sample());
      expect(out, contains("-H 'X-Trace: it'\\''s'"));
      expect(out, contains("--data-raw '{\"name\":\"O'\\''Neil\",\"role\":\"admin\"}'"));
      expect(out, isNot(contains('X-Off')));
      expect(out, isNot(contains('debug')));
    });

    test('round trip: parse(export(r)) keeps method, URL, headers and body', () {
      final r = sample();
      final back = _parse(exportCurl(r));
      expect(back.method, r.method);
      expect(back.rawUrl, r.rawUrl);
      expect(_headers(back), ['Content-Type: application/json', "X-Trace: it's"]);
      expect(back.body.mode, BodyMode.raw);
      expect(back.body.raw, r.body.raw);
      expect(back.settings.followRedirects, isTrue);
    });

    test('round trip for urlencoded and form-data bodies', () {
      final form = ApiRequest(
        method: 'POST',
        url: 'https://a.example.test/f',
        body: ApiBody(
          mode: BodyMode.urlencoded,
          urlencoded: [
            KvRow(key: 'a', value: 'x y&z'),
            KvRow(key: 'b', value: '2'),
          ],
        ),
      );
      final back = _parse(exportCurl(form));
      expect(back.body.mode, BodyMode.urlencoded);
      expect(back.body.urlencoded.map((f) => '${f.key}=${f.value}'), ['a=x y&z', 'b=2']);

      final multi = ApiRequest(
        method: 'PUT',
        url: 'https://a.example.test/m',
        body: ApiBody(
          mode: BodyMode.formdata,
          formdata: [
            KvRow(key: 'note', value: '@not-a-file', type: 'text'),
            KvRow(key: 'doc', type: 'file', src: 'C:\\Users\\me\\doc.pdf'),
          ],
        ),
      );
      final mb = _parse(exportCurl(multi));
      expect(mb.method, 'PUT');
      expect(mb.body.formdata.map((f) => '${f.key}|${f.type}|${f.value}|${f.src}'), [
        'note|text|@not-a-file|null',
        'doc|file||doc.pdf',
      ]);
    });

    test('sanitizes secrets and sensitive headers by default, keeps {{variables}}', () {
      final r = ApiRequest(
        url: 'https://a.example.test/',
        headers: [
          KvRow(key: 'Authorization', value: 'Bearer abc123'),
          KvRow(key: 'X-Session-Token', value: 'zzz'),
          KvRow(key: 'Cookie', value: '{{cookie}}'),
        ],
      );
      final out = exportCurl(r);
      expect(out, contains("'Authorization: <redacted>'"));
      expect(out, contains("'X-Session-Token: <redacted>'"));
      expect(out, contains("'Cookie: {{cookie}}'"));
      expect(out, isNot(contains('abc123')));
      expect(exportCurl(r, sanitize: false), contains('Bearer abc123'));
    });

    test('auth export: basic, bearer, api key query; unsupported auth omitted', () {
      final basic = ApiRequest(
        url: 'https://a.example.test',
        auth: ApiAuth(type: AuthTypes.basic, values: {'username': 'ana', 'password': 'pw'}),
      );
      expect(exportCurl(basic), contains("-u 'ana:<redacted>'"));
      final back = _parse(exportCurl(basic, sanitize: false));
      expect(back.auth!.values, {'username': 'ana', 'password': 'pw'});

      final bearer = ApiRequest(
        url: 'https://a.example.test',
        auth: ApiAuth(type: AuthTypes.bearer, values: {'token': '{{token}}'}),
      );
      expect(exportCurl(bearer), contains("-H 'Authorization: Bearer {{token}}'"));

      final key = ApiRequest(
        url: 'https://a.example.test/x',
        auth: ApiAuth(type: AuthTypes.apikey, values: {'key': 'api_key', 'value': 'k1', 'in': 'query'}),
      );
      expect(exportCurl(key), contains("'https://a.example.test/x?api_key=<redacted>'"));

      final digest = ApiRequest(
        url: 'https://a.example.test',
        auth: ApiAuth(type: 'digest', values: {'username': 'u', 'password': 'p'}),
      );
      final d = exportCurl(digest);
      expect(d, isNot(contains('-u')));
      expect(d, isNot(contains('#')));
    });

    test('GET without body has no -X; HEAD uses --head; timeout exported', () {
      final get = ApiRequest(
        url: 'https://a.example.test',
        settings: RequestSettings(timeoutMs: 15000, followRedirects: false),
      );
      expect(exportCurl(get), "curl \\\n  'https://a.example.test' \\\n  --max-time 15");
      expect(exportCurl(ApiRequest(method: 'HEAD', url: 'https://a.example.test')), startsWith('curl \\\n  --head'));
    });

    test('graphql body exported as JSON', () {
      final g = ApiRequest(
        method: 'POST',
        url: 'https://a.example.test/graphql',
        body: ApiBody(mode: BodyMode.graphql, graphqlQuery: '{ me { id } }', graphqlVariables: '{"a":1}'),
      );
      final back = _parse(exportCurl(g));
      expect(jsonDecode(back.body.raw), {
        'query': '{ me { id } }',
        'variables': {'a': 1},
      });
    });
  });
}
