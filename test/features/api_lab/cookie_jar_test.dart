import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/features/api_lab/engine/cookie_jar.dart';

void main() {
  final now = DateTime.utc(2026, 1, 1, 12);
  final api = Uri.parse('https://api.example.test/v1/users/list');

  group('parseSetCookie', () {
    test('host-only cookie with default path', () {
      final c = parseSetCookie('sid=abc123; HttpOnly', api, now: now)!;
      expect(c.name, 'sid');
      expect(c.value, 'abc123');
      expect(c.domain, 'api.example.test');
      expect(c.hostOnly, isTrue);
      expect(c.path, '/v1/users');
      expect(c.httpOnly, isTrue);
      expect(c.expires, isNull);
    });

    test('Domain attribute must domain-match the host', () {
      final ok = parseSetCookie('a=1; Domain=.example.test', api, now: now)!;
      expect(ok.domain, 'example.test');
      expect(ok.hostOnly, isFalse);
      expect(parseSetCookie('a=1; Domain=other.test', api, now: now), isNull);
      expect(
        parseSetCookie('a=1; Domain=test', api, now: now),
        isNull,
        reason: 'single-label (public-suffix-like) domain',
      );
    });

    test('IP hosts accept only an identical Domain', () {
      final ip = Uri.parse('http://127.0.0.1:8080/');
      expect(parseSetCookie('a=1; Domain=127.0.0.1', ip, now: now)!.domain, '127.0.0.1');
      expect(parseSetCookie('a=1; Domain=0.0.1', ip, now: now), isNull);
    });

    test('Max-Age takes precedence over Expires', () {
      final c = parseSetCookie('a=1; Expires=Wed, 21 Oct 2015 07:28:00 GMT; Max-Age=60', api, now: now)!;
      expect(c.expires, now.add(const Duration(seconds: 60)));
      final e = parseSetCookie('a=1; Expires=Wed, 21 Oct 2025 07:28:00 GMT', api, now: now)!;
      expect(e.expires, DateTime.utc(2025, 10, 21, 7, 28));
      expect(e.isExpired(now), isTrue);
    });

    test('lenient cookie dates', () {
      expect(parseCookieDate('Sun, 06 Nov 1994 08:49:37 GMT'), DateTime.utc(1994, 11, 6, 8, 49, 37));
      expect(parseCookieDate('Sunday, 06-Nov-94 08:49:37 GMT'), DateTime.utc(1994, 11, 6, 8, 49, 37));
      expect(parseCookieDate('Thu, 01-Jan-30 00:00:01 GMT'), DateTime.utc(2030, 1, 1, 0, 0, 1));
      expect(parseCookieDate('not a date'), isNull);
      expect(parseCookieDate('31 Feb 2026 10:00:00'), isNull);
    });

    test('Secure cookies are rejected from insecure origins; malformed headers ignored', () {
      expect(parseSetCookie('a=1; Secure', Uri.parse('http://api.example.test/'), now: now), isNull);
      expect(parseSetCookie('novalue', api, now: now), isNull);
      expect(parseSetCookie('=x', api, now: now), isNull);
    });
  });

  group('ApiCookieJar', () {
    test('domain, path and secure matching; longer paths first', () {
      final jar = ApiCookieJar(clock: () => now);
      jar.storeFrom(Uri.parse('https://api.example.test/'), [
        'root=1; Path=/',
        'v1=2; Path=/v1',
        'shared=3; Domain=example.test; Path=/',
        'sec=4; Secure; Path=/',
      ]);
      expect(jar.cookieHeaderFor(Uri.parse('https://api.example.test/v1/users')), 'v1=2; root=1; shared=3; sec=4');
      expect(
        jar.cookieHeaderFor(Uri.parse('http://api.example.test/v1')),
        'v1=2; root=1; shared=3',
        reason: 'secure cookie not over http',
      );
      expect(
        jar.cookieHeaderFor(Uri.parse('https://www.example.test/')),
        'shared=3',
        reason: 'host-only cookies stay on their host',
      );
      expect(
        jar.cookieHeaderFor(Uri.parse('https://api.example.test/v10')),
        'root=1; shared=3; sec=4',
        reason: '/v1 does not path-match /v10',
      );
      expect(jar.cookieHeaderFor(Uri.parse('https://elsewhere.test/')), isNull);
    });

    test('replacement by name/domain/path and deletion by expiry', () {
      final jar = ApiCookieJar(clock: () => now);
      final u = Uri.parse('https://api.example.test/');
      jar.storeFrom(u, ['a=1; Path=/']);
      jar.storeFrom(u, ['a=2; Path=/']);
      expect(jar.all().single.value, '2');
      jar.storeFrom(u, ['a=gone; Path=/; Max-Age=0']);
      expect(jar.all(), isEmpty);
    });

    test('expired cookies are purged as time passes', () {
      var t = now;
      final jar = ApiCookieJar(clock: () => t);
      jar.storeFrom(api, ['a=1; Max-Age=10; Path=/']);
      expect(jar.cookieHeaderFor(api), 'a=1');
      t = now.add(const Duration(seconds: 11));
      expect(jar.cookieHeaderFor(api), isNull);
    });

    test('bounded per domain', () {
      final jar = ApiCookieJar(clock: () => now, maxPerDomain: 3);
      jar.storeFrom(api, [for (var i = 0; i < 5; i++) 'c$i=$i; Path=/']);
      expect(jar.all().length, 3);
    });

    test('scopes are isolated', () {
      final jars = CookieJars(clock: () => now);
      jars.forScope('env-a').storeFrom(api, ['a=1; Path=/']);
      expect(jars.forScope('env-a').cookieHeaderFor(api), 'a=1');
      expect(jars.forScope('env-b').cookieHeaderFor(api), isNull);
      jars.clearAll();
      expect(jars.forScope('env-a').cookieHeaderFor(api), isNull);
    });
  });
}
