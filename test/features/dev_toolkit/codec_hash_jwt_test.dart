import 'dart:convert';
import 'dart:io';

import 'package:devfriend/core/utils/ids.dart';
import 'package:devfriend/features/dev_toolkit/logic/codec_tools.dart';
import 'package:devfriend/features/dev_toolkit/logic/hash_tools.dart';
import 'package:devfriend/features/dev_toolkit/logic/jwt_tools.dart';
import 'package:flutter_test/flutter_test.dart';

String _b64url(Object json) => base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

String _jwt(Map<String, dynamic> header, Map<String, dynamic> payload, {String sig = 'c2ln'}) => '${_b64url(header)}.${_b64url(payload)}.$sig';

void main() {
  group('Base64 (KIT-04)', () {
    // RFC 4648 §10 test vectors.
    const vectors = {'': '', 'f': 'Zg==', 'fo': 'Zm8=', 'foo': 'Zm9v', 'foob': 'Zm9vYg==', 'fooba': 'Zm9vYmE=', 'foobar': 'Zm9vYmFy'};

    test('RFC 4648 vectors encode and decode', () {
      vectors.forEach((plain, encoded) {
        expect(Base64Tools.encodeText(plain), encoded, reason: plain);
        if (encoded.isNotEmpty) expect(utf8.decode(Base64Tools.decode(encoded)), plain);
      });
    });

    test('URL-safe alphabet and padding options', () {
      const bytes = [0xfb, 0xff];
      expect(Base64Tools.encode(bytes), '+/8=');
      expect(Base64Tools.encode(bytes, urlSafe: true), '-_8=');
      expect(Base64Tools.encode(bytes, urlSafe: true, padding: false), '-_8');
      expect(Base64Tools.decode('-_8', urlSafe: true), bytes);
      expect(Base64Tools.decode('+/8='), bytes);
      expect(Base64Tools.encodeText('f', padding: false), 'Zg');
    });

    test('unpadded input is accepted unless padding is required', () {
      expect(utf8.decode(Base64Tools.decode('Zg')), 'f');
      expect(() => Base64Tools.decode('Zg', requirePadding: true), throwsA(isA<Base64Error>()));
      expect(utf8.decode(Base64Tools.decode('Zg==', requirePadding: true)), 'f');
    });

    test('invalid input is explicit, with the position, and never repaired', () {
      expect(() => Base64Tools.decode(''), throwsA(isA<Base64Error>()));
      expect(() => Base64Tools.decode('Z'), throwsA(isA<Base64Error>().having((e) => e.message, 'message', contains('Invalid length'))));
      expect(() => Base64Tools.decode('Zm9v!'), throwsA(isA<Base64Error>().having((e) => e.position, 'position', 4)));
      expect(() => Base64Tools.decode('Zg=a'), throwsA(isA<Base64Error>().having((e) => e.message, 'message', contains('after padding'))));
      expect(() => Base64Tools.decode('Zg==='), throwsA(isA<Base64Error>()));
      // Wrong alphabet for the selected variant.
      expect(() => Base64Tools.decode('-_8=', urlSafe: false), throwsA(isA<Base64Error>().having((e) => e.message, 'message', contains('URL-safe'))));
      expect(() => Base64Tools.decode('+/8=', urlSafe: true), throwsA(isA<Base64Error>().having((e) => e.message, 'message', contains('standard'))));
    });

    test('Unicode text round-trips; wrapped input is accepted; binary is detected', () {
      const text = 'Hello, DevFriend! Ünïcödé ✓ 😀 مرحبا';
      final enc = Base64Tools.encodeText(text);
      expect(utf8.decode(Base64Tools.decode(enc)), text);
      final wrapped = '${enc.substring(0, 10)}\r\n${enc.substring(10)}';
      expect(utf8.decode(Base64Tools.decode(wrapped)), text);
      expect(Base64Tools.tryUtf8([0xff, 0xfe, 0x00]), isNull);
      expect(Base64Tools.hexPreview([0, 15, 255]), '00 0f ff');
    });
  });

  group('URL encode/decode (KIT-05)', () {
    test('component mode encodes reserved characters and Unicode as UTF-8', () {
      expect(UrlTools.encodeComponent('a b&c=d/é'), 'a%20b%26c%3Dd%2F%C3%A9');
      expect(UrlTools.encodeComponent('a b', spaceAsPlus: true), 'a+b');
      expect(UrlTools.encodeComponent('😀'), '%F0%9F%98%80');
      expect(UrlTools.encodeComponent('A-z_0.9~'), 'A-z_0.9~');
    });

    test('full mode keeps the URL structure and existing escapes', () {
      expect(UrlTools.encodeFull('https://api.example.test/a b?q=café&x=1#f'), 'https://api.example.test/a%20b?q=caf%C3%A9&x=1#f');
      expect(UrlTools.encodeFull('https://x.test/a%20b'), 'https://x.test/a%20b');
      expect(UrlTools.encodeFull('https://x.test/100%'), 'https://x.test/100%25');
    });

    test('decode: component vs full mode', () {
      expect(UrlTools.decode('caf%C3%A9%20latte'), 'café latte');
      expect(UrlTools.decode('a+b', plusAsSpace: true), 'a b');
      expect(UrlTools.decode('a+b'), 'a+b');
      // Full mode keeps escaped delimiters so the URL keeps its meaning.
      expect(UrlTools.decode('https://x.test/?path=a%2Fb&q=%C3%A9', full: true), 'https://x.test/?path=a%2Fb&q=é');
      expect(UrlTools.decode('a%2Fb'), 'a/b');
      expect(UrlTools.run(UrlMode.decodeComponent, UrlTools.run(UrlMode.encodeComponent, 'ü / 😀 & ?')), 'ü / 😀 & ?');
    });

    test('malformed escapes and invalid UTF-8 are errors', () {
      expect(() => UrlTools.decode('%2'), throwsA(isA<UrlError>().having((e) => e.position, 'position', 0)));
      expect(() => UrlTools.decode('ab%zz'), throwsA(isA<UrlError>().having((e) => e.position, 'position', 2)));
      expect(() => UrlTools.decode('%C3'), throwsA(isA<UrlError>()));
    });

    test('parts preview', () {
      final p = UrlTools.parts('https://user@api.example.test:8443/v1/items?q=a%20b&q=c#top')!;
      expect(p, containsAll(<(String, String)>[('Scheme', 'https'), ('Host', 'api.example.test'), ('Port', '8443'), ('Path', '/v1/items'), ('Query: q', 'a b'), ('Query: q', 'c'), ('Fragment', 'top')]));
      expect(UrlTools.parts('not a url'), isNull);
    });
  });

  group('Hashes (KIT-08)', () {
    test('known vectors', () {
      expect(HashTools.text('abc', HashAlgo.sha256), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(HashTools.text('', HashAlgo.sha256), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
      expect(HashTools.text('abc', HashAlgo.sha512),
          'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f');
      expect(HashTools.text('abc', HashAlgo.md5), '900150983cd24fb0d6963f7d28e17f72');
      expect(HashTools.text('', HashAlgo.md5), 'd41d8cd98f00b204e9800998ecf8427e');
      expect(HashTools.text('abc', HashAlgo.sha1), 'a9993e364706816aba3e25717850c26c9cd0d89d');
      expect(HashTools.text('', HashAlgo.sha1), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
    });

    test('legacy flags and hex lengths', () {
      expect(HashAlgo.values.first, HashAlgo.sha256);
      expect(HashAlgo.md5.legacy && HashAlgo.sha1.legacy, isTrue);
      expect(HashAlgo.sha256.legacy || HashAlgo.sha512.legacy, isFalse);
      for (final a in HashAlgo.values) {
        expect(HashTools.text('x', a).length, a.hexLength);
      }
    });

    test('expected-hash comparison accepts common forms', () {
      const abc = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
      expect(HashTools.compare(abc, abc.toUpperCase(), HashAlgo.sha256), HashMatch.match);
      expect(HashTools.compare(abc, 'sha256:$abc', HashAlgo.sha256), HashMatch.match);
      expect(HashTools.compare(abc, '$abc  release.zip', HashAlgo.sha256), HashMatch.match);
      expect(HashTools.compare(abc, abc.replaceFirst('b', 'c'), HashAlgo.sha256), HashMatch.mismatch);
      expect(HashTools.compare(abc, 'xyz', HashAlgo.sha256), HashMatch.invalidExpected);
      expect(HashTools.compare(abc, '900150983cd24fb0d6963f7d28e17f72', HashAlgo.sha256), HashMatch.invalidExpected);
    });

    test('file hashing streams in an isolate and matches the in-memory digest', () async {
      final dir = Directory.systemTemp.createTempSync('kit_hash');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}/data.bin');
      final data = List<int>.generate(300000, (i) => i % 251);
      f.writeAsBytesSync(data);
      final job = await FileHashJob.start(f.path, HashAlgo.sha256);
      final events = await job.events.toList();
      final done = events.whereType<HashDone>().single;
      expect(done.hex, HashTools.bytes(data, HashAlgo.sha256));
      expect(done.bytes, data.length);
      expect(events.whereType<HashProgress>(), isNotEmpty);
      expect(f.readAsBytesSync().length, data.length); // source untouched
    });

    test('missing file reports a readable failure', () async {
      final job = await FileHashJob.start('${Directory.systemTemp.path}/devfriend-missing-${DateTime.now().microsecondsSinceEpoch}.bin', HashAlgo.sha256);
      final events = await job.events.toList();
      expect(events.whereType<HashFailed>().single.message, contains('could not be read'));
    });
  });

  group('UUID v4 (KIT-07)', () {
    test('format, version and RFC 4122 variant', () {
      final re = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
      final all = List.generate(1000, (_) => Ids.uuid());
      for (final u in all) {
        expect(re.hasMatch(u), isTrue, reason: u);
        expect(Ids.isUuid(u), isTrue);
      }
      expect(all.toSet().length, all.length);
    });
  });

  group('JWT inspector (KIT-06)', () {
    final now = DateTime.utc(2026, 6, 1, 12);
    int s(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

    test('valid JWS: header, claims and labelled time claims', () {
      final t = _jwt({'alg': 'HS256', 'typ': 'JWT'}, {'sub': 'demo', 'iat': s(now) - 60, 'nbf': s(now) - 60, 'exp': s(now) + 3600});
      final d = JwtTools.decode('Bearer $t', now: now);
      expect(d.kind, JwtKind.jws);
      expect(d.algorithm, 'HS256');
      expect(d.payload!['sub'], 'demo');
      expect(d.expired, isFalse);
      expect(d.notYetValid, isFalse);
      expect(d.signatureLength, 3);
      expect({for (final c in d.timeClaims) c.name: c.label}, {'exp': 'Expires', 'nbf': 'Not before', 'iat': 'Issued at'});
      expect(d.timeClaims.firstWhere((c) => c.name == 'exp').time, now.add(const Duration(hours: 1)));
      expect(d.warnings, isEmpty);
    });

    test('expired, not-yet-valid and issued-in-future are labelled', () {
      expect(JwtTools.decode(_jwt({'alg': 'HS256'}, {'exp': s(now) - 1}), now: now).expired, isTrue);
      expect(JwtTools.decode(_jwt({'alg': 'HS256'}, {'exp': s(now)}), now: now).expired, isTrue, reason: 'exp is exclusive');
      expect(JwtTools.decode(_jwt({'alg': 'HS256'}, {'nbf': s(now) + 600}), now: now).notYetValid, isTrue);
      expect(JwtTools.decode(_jwt({'alg': 'HS256'}, {'iat': s(now) + 3600}), now: now).status, contains(ClaimTimeStatus.issuedInFuture));
    });

    test('the bundled example decodes and is expired', () {
      final d = JwtTools.decode('eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.'
          'eyJzdWIiOiJkZW1vLXVzZXIiLCJuYW1lIjoiQWRhIEV4YW1wbGUiLCJyb2xlIjoidGVzdGVyIiwiaWF0IjoxNTc3ODM2ODAwLCJleHAiOjE1Nzc4NDA0MDB9.'
          'c2lnbmF0dXJlLW5vdC12ZXJpZmllZA', now: now);
      expect(d.payload!['name'], 'Ada Example');
      expect(d.expired, isTrue);
    });

    test('suspicious claims produce warnings, not failures', () {
      final none = JwtTools.decode('${_b64url({'alg': 'none'})}.${_b64url({'sub': 'x'})}.', now: now);
      expect(none.warnings.join(), contains('unsigned'));
      final ms = JwtTools.decode(_jwt({'alg': 'HS256'}, {'exp': now.millisecondsSinceEpoch}), now: now);
      expect(ms.warnings.join(), contains('milliseconds'));
      final bad = JwtTools.decode(_jwt({'alg': 'HS256'}, {'exp': 'tomorrow'}), now: now);
      expect(bad.timeClaims.single.time, isNull);
      expect(bad.warnings.join(), contains('NumericDate'));
    });

    test('five-part JWE shows only the protected header', () {
      final jwe = '${_b64url({'alg': 'RSA-OAEP', 'enc': 'A256GCM'})}.ZW5j.aXY.Y2lwaGVy.dGFn';
      final d = JwtTools.decode(jwe, now: now);
      expect(d.kind, JwtKind.jwe);
      expect(d.header['enc'], 'A256GCM');
      expect(d.payload, isNull);
      expect(d.warnings.first, contains('encrypted'));
    });

    test('malformed tokens are rejected with a reason', () {
      expect(() => JwtTools.decode('', now: now), throwsA(isA<JwtError>()));
      expect(() => JwtTools.decode('abc', now: now), throwsA(isA<JwtError>().having((e) => e.message, 'message', contains('has 1'))));
      expect(() => JwtTools.decode('a.b', now: now), throwsA(isA<JwtError>()));
      expect(() => JwtTools.decode('a.b.c.d', now: now), throwsA(isA<JwtError>()));
      expect(() => JwtTools.decode('!!!.e30.c2ln', now: now), throwsA(isA<JwtError>().having((e) => e.message, 'message', contains('Base64URL'))));
      expect(() => JwtTools.decode('${base64Url.encode(utf8.encode('not json')).replaceAll('=', '')}.e30.c2ln', now: now),
          throwsA(isA<JwtError>().having((e) => e.message, 'message', contains('not valid JSON'))));
      expect(() => JwtTools.decode('${_b64url({'alg': 'dir', 'enc': 'A128GCM'})}.e30.c2ln', now: now), throwsA(isA<JwtError>().having((e) => e.message, 'message', contains('JWE'))));
      expect(() => JwtTools.decode('a b.c.d', now: now), throwsA(isA<JwtError>()));
    });

    test('relative time labels', () {
      expect(JwtTools.relative(now.add(const Duration(hours: 2, minutes: 5)), now), 'in 2 h 5 min');
      expect(JwtTools.relative(now.subtract(const Duration(days: 3)), now), '3 d 0 h ago');
    });
  });
}
