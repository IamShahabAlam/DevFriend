import 'package:devfriend/domain/api_lab/json_tokens.dart';
import 'package:devfriend/domain/api_lab/model.dart';
import 'package:devfriend/domain/api_lab/request_builder.dart';
import 'package:devfriend/domain/api_lab/variable_suggest.dart';
import 'package:devfriend/domain/api_lab/variables.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('openReferenceAt finds the reference around the cursor only', () {
    expect(openReferenceAt('https://x/{{ho', 14)!.query, 'ho');
    expect(openReferenceAt('{{', 2)!.query, '');
    expect(openReferenceAt('{{a}}/b', 7), isNull);
    expect(openReferenceAt('plain', 5), isNull);
    expect(openReferenceAt('{{a', 1), isNull);
    expect(openReferenceAt('{{a', 99), isNull);
    final mid = openReferenceAt('{{host}}/v1', 4)!;
    expect((mid.start, mid.end, mid.query), (0, 8, 'ho'));
    final open = openReferenceAt('{{ho/v1', 4)!;
    expect(open.end, 4, reason: 'the rest of the URL is kept');
  });

  test('completeReference inserts and places the cursor after the braces', () {
    expect(completeReference('{{ho/v1', openReferenceAt('{{ho/v1', 4)!, 'host'), ('{{host}}/v1', 8));
    expect(completeReference('{{ho}}/v1', openReferenceAt('{{ho}}/v1', 4)!, 'host'), ('{{host}}/v1', 8));
  });

  test('suggestions rank usable and prefix matches first and never preview secrets', () {
    final ctx = ResolutionContext.fromEntries(
      globals: [VariableEntry(key: 'myHost', value: 'g')],
      environment: [VariableEntry(key: 'host', value: 'h'), VariableEntry(key: 'hostKey', value: 's3', secret: true), VariableEntry(key: 'hostOff', value: 'x', enabled: false)],
    );
    final s = suggestVariables(ctx, 'HOST');
    expect(s.map((x) => x.name), ['host', 'hostKey', 'myHost', 'hostOff']);
    expect(s[1].preview, isEmpty);
    expect(s.last.usable, isFalse);
    expect(suggestVariables(ctx, r'$time').single.name, r'$timestamp');
  });

  test('similarNames offers near misses only', () {
    expect(similarNames('baseUlr', ['baseUrl', 'token', 'x']), ['baseUrl']);
    expect(similarNames('base_url', ['baseUrl']), ['baseUrl']);
    expect(similarNames('tenant', ['baseUrl', 'token']), isEmpty);
  });

  test('renameReferences changes every field of the request and only whole names', () {
    final r = ApiRequest(headers: [KvRow(key: 'X', value: '{{ a }}')], body: ApiBody(mode: BodyMode.raw, raw: '{{a}}{{ab}}'))..setRawUrl('{{a}}/p?q={{a}}');
    expect(renameReferences(r, 'a', 'b', dryRun: true), 4);
    expect(r.rawUrl, '{{a}}/p?q={{a}}');
    renameReferences(r, 'a', 'b');
    expect(r.rawUrl, '{{b}}/p?q={{b}}');
    expect(r.headers.single.value, '{{b}}');
    expect(r.body.raw, '{{b}}{{ab}}');
  });

  test('jsonTokens classifies keys, strings, numbers, booleans and null, also when truncated', () {
    const t = r'{"a\"b": "x: 1", "n": -1.5e3, "t": true, "z": null, "cut": "unfin';
    final got = [for (final k in jsonTokens(t)) if (k.kind != JsonTokenKind.punctuation) (t.substring(k.start, k.end), k.kind)];
    expect(got, [
      (r'"a\"b"', JsonTokenKind.key),
      ('"x: 1"', JsonTokenKind.string),
      ('"n"', JsonTokenKind.key),
      ('-1.5e3', JsonTokenKind.number),
      ('"t"', JsonTokenKind.key),
      ('true', JsonTokenKind.boolean),
      ('"z"', JsonTokenKind.key),
      ('null', JsonTokenKind.nullValue),
      ('"cut"', JsonTokenKind.key),
    ]);
    expect(jsonTokens('[1,2,3,4]', max: 3), hasLength(3));
  });

  test('matchRanges merges overlaps', () {
    expect(matchRanges('/Users/users', ['users', 'ser']), [(1, 6), (7, 12)]);
    expect(matchRanges('abc', ['']), isEmpty);
  });

  test('splitDisplayUrl separates origin and path', () {
    expect(splitDisplayUrl('https://a.test/v1?x=1'), ('https://a.test', '/v1?x=1'));
    expect(splitDisplayUrl('{{baseUrl}}/v1'), ('{{baseUrl}}', '/v1'));
    expect(splitDisplayUrl('https://a.test'), ('https://a.test', '/'));
    expect(splitDisplayUrl('a.test/v1'), ('a.test', '/v1'));
    expect(splitDisplayUrl('/v1'), ('', '/v1'));
    expect(splitDisplayUrl(''), ('', ''));
  });
}
