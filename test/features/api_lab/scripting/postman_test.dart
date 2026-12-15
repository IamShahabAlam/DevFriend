import 'dart:convert';

import 'package:devfriend/features/api_lab/scripting/script_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'script_harness.dart';

const String _usersBody = '''
{
  "data": {
    "token": "eyJhbGciOiJIUzI1NiJ9.payload.sig",
    "expiresIn": 3600,
    "user": { "id": 42, "name": "Ada", "roles": ["admin", "dev"], "active": true }
  },
  "items": [
    { "id": 1, "price": 9.5, "tags": ["a"] },
    { "id": 2, "price": 20, "tags": [] },
    { "id": 3, "price": 4.25, "tags": ["b", "c"] }
  ],
  "next": null
}
''';

void main() {
  group('realistic post-response scripts', () {
    test('token extraction into the environment', () {
      final scopes = ScriptScopes(environment: {'baseUrl': 'https://api.example.test'});
      final r = run('''
        const json = pm.response.json();
        pm.environment.set("token", json.data.token);
        pm.environment.set("userId", json.data.user.id);
        pm.environment.set("expiresAt", Date.now() + json.data.expiresIn * 1000 > 0);
        pm.collectionVariables.set("roles", json.data.user.roles);
        pm.globals.set("lastUser", json.data.user);
      ''', scopes: scopes, response: jsonResponse(_usersBody));
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.changes.environment, {'token': 'eyJhbGciOiJIUzI1NiJ9.payload.sig', 'userId': '42', 'expiresAt': 'true'});
      expect(r.changes.collection, {'roles': '["admin","dev"]'});
      expect(jsonDecode(r.changes.globals['lastUser']!), {'id': 42, 'name': 'Ada', 'roles': ['admin', 'dev'], 'active': true});
      expect(scopes.environment, {'baseUrl': 'https://api.example.test'}, reason: 'input maps must not be modified');
    });

    test('status and JSON assertions with pm.expect chains', () {
      final r = run('''
        pm.test("Status code is 200", function () { pm.response.to.have.status(200); });
        pm.test("Status is OK", () => pm.response.to.have.status("OK"));
        pm.test("Response is ok and json", () => { pm.response.to.be.ok; pm.response.to.be.json; pm.response.to.be.success; });
        pm.test("Content-Type header", () => {
          pm.response.to.have.header("content-type");
          pm.expect(pm.response.headers.get("Content-Type")).to.include("application/json");
        });
        pm.test("Body shape", () => {
          const json = pm.response.json();
          pm.expect(json).to.be.an("object");
          pm.expect(json.data.user).to.have.property("name", "Ada");
          pm.expect(json.data.user).to.have.property("id").that.is.a("number").and.is.above(0);
          pm.expect(json.data.user.roles).to.be.an("array").that.includes("admin").and.has.lengthOf(2);
          pm.expect(json.data.user.roles).to.have.members(["dev", "admin"]);
          pm.expect(json.data.user).to.have.all.keys("id", "name", "roles", "active");
          pm.expect(json.data.user).to.include.keys("id");
          pm.expect(json.data.user).to.deep.include({ name: "Ada" });
          pm.expect(json.data.user.active).to.be.true;
          pm.expect(json.next).to.be.null;
          pm.expect(json.missing).to.be.undefined;
          pm.expect(json.data.token).to.be.a("string").and.not.be.empty;
          pm.expect(json.data.token).to.match(/^eyJ/);
          pm.expect(json.data.expiresIn).to.be.within(60, 86400);
          pm.expect(json.items).to.have.length.above(2);
          pm.expect(json.items[0]).to.eql({ id: 1, price: 9.5, tags: ["a"] });
          pm.expect(json.data.user.id).to.be.oneOf([41, 42]);
          pm.expect(json.data.user.id).to.not.equal(7);
          pm.expect(pm.response.responseTime).to.be.below(1000);
          pm.expect(pm.response.code).to.be.at.least(200).and.at.most(299);
        });
        pm.test("jsonBody helper", () => { pm.response.to.have.jsonBody("data.user.roles[1]", "dev"); pm.response.to.have.jsonBody("items"); });
      ''', response: jsonResponse(_usersBody));
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect([for (final t in r.tests) '${t.name}: ${t.status.name} ${t.message ?? ''}'.trim()], [
        'Status code is 200: passed',
        'Status is OK: passed',
        'Response is ok and json: passed',
        'Content-Type header: passed',
        'Body shape: passed',
        'jsonBody helper: passed',
      ]);
    });

    test('iterating response arrays', () {
      final r = run('''
        const { items } = pm.response.json();
        let total = 0;
        items.forEach(item => { total += item.price; });
        for (const item of items) {
          pm.test(`item \${item.id} has a positive price`, () => pm.expect(item.price).to.be.above(0));
        }
        const tagged = items.filter(i => i.tags.length > 0).map(i => i.id);
        pm.expect(tagged).to.eql([1, 3]);
        pm.variables.set("total", total.toFixed(2));
        console.log("total", total, "ids", items.map(i => i.id).join("|"));
      ''', response: jsonResponse(_usersBody));
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.tests.map((t) => t.name), ['item 1 has a positive price', 'item 2 has a positive price', 'item 3 has a positive price']);
      expect(r.tests.every((t) => t.status == ScriptTestStatus.passed), isTrue);
      expect(r.changes.local, {'total': '33.75'});
      expect(r.console.single.text, 'total 33.75 ids 1|2|3');
    });

    test('response accessors', () {
      final res = jsonResponse('{"a":1}', code: 201, status: 'Created', headers: const [
        MapEntry('Set-Cookie', 'session=abc123; Path=/; HttpOnly'),
        MapEntry('X-Multi', 'one'),
        MapEntry('x-multi', 'two'),
      ]);
      expect(out('''
        console.log(pm.response.code, pm.response.status, pm.response.responseTime, pm.response.text(), pm.response.reason());
        console.log(pm.response.headers.get("x-multi"), pm.response.headers.has("X-MULTI"), pm.response.headers.has("x-multi", "one"), pm.response.headers.count());
        console.log(pm.cookies.get("session"), pm.cookies.has("nope"), pm.response.responseSize);
        pm.response.headers.each(h => console.log(h.key + "=" + h.value));
      ''', response: res), '201 Created 120 {"a":1} Created\none true true 3\nabc123 false 7\nSet-Cookie=session=abc123; Path=/; HttpOnly\nX-Multi=one\nx-multi=two');
    });

    test('pm.response.json() on invalid JSON is a catchable error', () {
      final r = run('''
        pm.test("parses", () => { pm.response.json(); });
        try { pm.response.json(); } catch (e) { console.log("caught", e.name); }
      ''', response: jsonResponse('<html>oops</html>'));
      expect(r.outcome, ScriptOutcome.completed);
      expect(r.tests.single.status, ScriptTestStatus.error);
      expect(r.tests.single.message, startsWith('JSONError'));
      expect(r.console.single.text, 'caught JSONError');
    });
  });

  group('pm.test', () {
    test('passed, failed and error statuses; the script continues after failures', () {
      final r = run('''
        pm.test("passes", () => pm.expect(1).to.equal(1));
        pm.test("fails", () => pm.expect(1).to.equal(2));
        pm.test("errors", () => { null.boom; });
        pm.test("thrown string", () => { throw "plain"; });
        pm.test("no function");
        pm.test("done callback failure", (done) => { done(new Error("async-style")); });
        pm.test("done callback ok", (done) => { done(); });
        console.log("still running");
        pm.environment.set("reached", "yes");
      ''');
      expect(r.outcome, ScriptOutcome.completed, reason: 'failed tests do not fail the script');
      expect([for (final t in r.tests) (t.name, t.status)], [
        ('passes', ScriptTestStatus.passed),
        ('fails', ScriptTestStatus.failed),
        ('errors', ScriptTestStatus.error),
        ('thrown string', ScriptTestStatus.error),
        ('no function', ScriptTestStatus.error),
        ('done callback failure', ScriptTestStatus.error),
        ('done callback ok', ScriptTestStatus.passed),
      ]);
      expect(r.tests[1].message, 'expected 1 to equal 2');
      expect(r.tests[2].message, "TypeError: Cannot read properties of null (reading 'boom')");
      expect(r.tests[3].message, 'plain');
      expect(r.console.single.text, 'still running');
      expect(r.changes.environment, {'reached': 'yes'});
    });

    test('a failing top-level pm.expect is a runtime error with the line', () {
      final r = run('const a = 1;\npm.expect(a).to.equal(2);\nconsole.log("never");');
      expect(r.outcome, ScriptOutcome.runtimeError);
      expect(r.error, 'AssertionError: expected 1 to equal 2');
      expect(r.errorLine, 2);
      expect(r.console, isEmpty);
    });

    test('Chai-style failure messages', () {
      String msg(String assertion, {String body = '{"a":1,"list":[1,2,3]}', int code = 200}) {
        final r = run('pm.test("t", () => { $assertion; });', response: jsonResponse(body, code: code));
        expect(r.tests.single.status, ScriptTestStatus.failed, reason: assertion);
        return r.tests.single.message!;
      }

      expect(msg('pm.response.to.have.status(200)', code: 404), 'expected response to have status code 200 but got 404');
      expect(msg('pm.response.to.be.ok', code: 500), 'expected response code to be 200 but found 500');
      expect(msg('pm.response.to.be.success', code: 302), 'expected response code to be 2XX but found 302');
      expect(msg('pm.response.to.have.header("X-Missing")'), "expected response to have header with key 'X-Missing'");
      expect(msg('pm.expect("abc").to.equal("abd")'), "expected 'abc' to equal 'abd'");
      expect(msg('pm.expect(5).to.not.equal(5)'), 'expected 5 to not equal 5');
      expect(msg('pm.expect({a: 1}).to.eql({a: 2})'), 'expected { a: 1 } to deeply equal { a: 2 }');
      expect(msg('pm.expect([1, 2]).to.include(3)'), 'expected [ 1, 2 ] to include 3');
      expect(msg('pm.expect("hello").to.include("xyz")'), "expected 'hello' to include 'xyz'");
      expect(msg('pm.expect({a: 1}).to.have.property("b")'), "expected { a: 1 } to have property 'b'");
      expect(msg('pm.expect(3).to.be.above(5)'), 'expected 3 to be above 5');
      expect(msg('pm.expect(3).to.be.below(1)'), 'expected 3 to be below 1');
      expect(msg('pm.expect("x").to.be.a("number")'), "expected 'x' to be a number");
      expect(msg('pm.expect(1).to.be.an("array")'), 'expected 1 to be an array');
      expect(msg('pm.expect([]).to.not.be.empty'), 'expected [] not to be empty');
      expect(msg('pm.expect(null).to.exist'), 'expected null to exist');
      expect(msg('pm.expect(0).to.be.ok'), 'expected 0 to be truthy');
      expect(msg('pm.expect([1,2,3]).to.have.lengthOf(2)'), 'expected [ 1, 2, 3 ] to have a length of 2 but got 3');
      expect(msg('pm.expect(7).to.be.within(1, 5)'), 'expected 7 to be within 1..5');
      expect(msg('pm.expect("abc").to.match(/^z/)'), "expected 'abc' to match /^z/");
      expect(msg('pm.expect(3).to.be.oneOf([1, 2])'), 'expected 3 to be one of [ 1, 2 ]');
      expect(msg('pm.expect({a: 1}).to.have.all.keys("a", "b")'), "expected { a: 1 } to have keys 'a', and 'b'");
      expect(msg('pm.expect(1, "custom note").to.equal(2)'), 'custom note: expected 1 to equal 2');
      expect(msg('pm.response.to.have.jsonBody("a", 2)'), "expected response body json at 'a' to equal 2 but got 1");
      expect(msg('pm.expect(true).to.be.false'), 'expected true to be false');
    });

    test('unsupported Chai chains stop with unsupported, naming the chain', () {
      final r = run('''
        pm.test("ok first", () => pm.expect(1).to.equal(1));
        pm.test("uses sealed", () => pm.expect({}).to.be.sealed);
        pm.test("never reached", () => pm.expect(1).to.equal(1));
      ''');
      expect(r.outcome, ScriptOutcome.unsupported);
      expect(r.error, contains('pm.expect(…).to.be.sealed'));
      expect(r.unsupportedApis, ['pm.expect(…).to.be.sealed']);
      expect([for (final t in r.tests) (t.name, t.status)], [
        ('ok first', ScriptTestStatus.passed),
        ('uses sealed', ScriptTestStatus.error),
      ]);
      expect(r.tests[1].message, contains('pm.expect(…).to.be.sealed'));
      expect(r.errorLine, 2);
    });

    test('unsupported Chai chains cannot be swallowed by try/catch', () {
      final r = run('try { pm.expect({}).to.be.frozen; } catch (e) { console.log("swallowed"); }');
      expect(r.outcome, ScriptOutcome.unsupported);
      expect(r.unsupportedApis, ['pm.expect(…).to.be.frozen']);
      expect(r.console, isEmpty);
      expect(engine.analyze('pm.expect({}).to.be.frozen').unsupportedApis, ['pm.expect(…).to.be.frozen']);
      expect(engine.analyze('pm.response.to.have.statusCode(200)').unsupportedApis, ['pm.response.to.have.statusCode']);
      expect(engine.analyze('pm.expect(x).to.have.property("a").that.respondTo("f")').unsupportedApis, ['pm.expect(…).to.have.property.that.respondTo']);
      expect(engine.analyze('pm.expect(x).to.have.property("a").that.is.a("string")').supported, isTrue);
    });
  });

  group('variables', () {
    ScriptScopes layered() => ScriptScopes(
          globals: {'v': 'global', 'g': 'g-only', 'host': 'api.example.test'},
          collection: {'v': 'collection', 'c': 'c-only'},
          environment: {'v': 'environment', 'e': 'e-only', 'url': 'https://{{host}}/v1'},
          iterationData: {'v': 'iteration', 'i': 'i-only'},
          local: {'v': 'local', 'l': 'l-only'},
        );

    test('precedence: global < collection < environment < iterationData < local', () {
      expect(out('console.log(pm.variables.get("v"), pm.variables.get("g"), pm.variables.get("c"), pm.variables.get("e"), pm.variables.get("i"), pm.variables.get("l"))', scopes: layered()),
          'local g-only c-only e-only i-only l-only');
      final s = layered();
      s.local.remove('v');
      expect(out('console.log(pm.variables.get("v"))', scopes: s), 'iteration');
      final s2 = ScriptScopes(globals: {'v': 'global'}, collection: {'v': 'collection'}, environment: {'v': 'environment'});
      expect(out('console.log(pm.variables.get("v"))', scopes: s2), 'environment');
      expect(out('console.log(pm.variables.get("v"))', scopes: ScriptScopes(globals: {'v': 'global'}, collection: {'v': 'collection'})), 'collection');
      expect(out('console.log(pm.variables.get("v"), pm.variables.has("nope"), pm.variables.get("nope"))', scopes: ScriptScopes(globals: {'v': 'global'})),
          'global false undefined');
    });

    test('each scope reads only its own values', () {
      expect(out('console.log(pm.globals.get("v"), pm.collectionVariables.get("v"), pm.environment.get("v"), pm.iterationData.get("v"), pm.environment.get("g"))', scopes: layered()),
          'global collection environment iteration undefined');
      expect(out('console.log(JSON.stringify(pm.iterationData.toObject()), pm.iterationData.has("i"))', scopes: layered()), '{"v":"iteration","i":"i-only"} true');
    });

    test('script writes are staged, visible to later reads, and never touch the inputs', () {
      final s = layered();
      final r = run('''
        pm.environment.set("e", "changed");
        pm.environment.set("newKey", 5);
        pm.globals.unset("g");
        pm.collectionVariables.set("c", { nested: [1] });
        pm.variables.set("l", "local2");
        console.log(pm.environment.get("e"), pm.environment.get("newKey"), pm.globals.get("g"), pm.globals.has("g"), pm.variables.get("l"));
        console.log(pm.variables.get("e"), JSON.stringify(pm.collectionVariables.toObject()));
      ''', scopes: s);
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.console.map((l) => l.text), ['changed 5 undefined false local2', 'changed {"v":"collection","c":"{\\"nested\\":[1]}"}']);
      expect(r.changes.environment, {'e': 'changed', 'newKey': '5'});
      expect(r.changes.globals, {'g': null}, reason: 'unset is a null value');
      expect(r.changes.collection, {'c': '{"nested":[1]}'});
      expect(r.changes.local, {'l': 'local2'});
      expect(s.environment, {'v': 'environment', 'e': 'e-only', 'url': 'https://{{host}}/v1'});
      expect(s.globals['g'], 'g-only');
      expect(s.local['l'], 'l-only');
    });

    test('value conversion follows String(value), objects via JSON', () {
      final r = run('''
        pm.environment.set("n", 1.50); pm.environment.set("b", false); pm.environment.set("nul", null);
        pm.environment.set("und", undefined); pm.environment.set("arr", [1, "a"]); pm.environment.set("s", "text");
      ''');
      expect(r.changes.environment, {'n': '1.5', 'b': 'false', 'nul': 'null', 'und': 'undefined', 'arr': '[1,"a"]', 's': 'text'});
    });

    test('set then unset of a new key leaves no change; unset of an existing key is null', () {
      final r = run('pm.environment.set("tmp", "x"); pm.environment.unset("tmp"); pm.environment.unset("e"); pm.environment.unset("never");',
          scopes: ScriptScopes(environment: {'e': '1'}));
      expect(r.changes.environment, {'e': null});
    });

    test('clear stages a null for every key', () {
      final r = run('pm.globals.clear(); console.log(pm.globals.get("a"))', scopes: ScriptScopes(globals: {'a': '1', 'b': '2'}));
      expect(r.changes.globals, {'a': null, 'b': null});
      expect(r.console.single.text, 'undefined');
    });

    test('changes from a failed script are still reported but the outcome says not to commit', () {
      final r = run('pm.environment.set("half", "done"); throw new Error("later failure");');
      expect(r.outcome, ScriptOutcome.runtimeError);
      expect(r.changes.environment, {'half': 'done'});
    });

    test('pm.iterationData is read-only', () {
      final r = run('pm.iterationData.set("x", 1)', scopes: layered());
      expect(r.outcome, ScriptOutcome.unsupported);
      expect(r.unsupportedApis, ['pm.iterationData.set']);
      final r2 = run('pm.iterationData.x = 1');
      expect(r2.outcome, ScriptOutcome.runtimeError);
      expect(r2.error, contains('read only'));
    });

    test('pm.variables.replaceIn resolves recursively across scopes, keeps unknowns, supports dynamic variables', () {
      final r = run(r'''
        console.log(pm.variables.replaceIn("{{url}}/users/{{l}}?x={{missing}}"));
        const guid = pm.variables.replaceIn("{{$guid}}");
        const ts = pm.variables.replaceIn("{{$timestamp}}");
        const iso = pm.variables.replaceIn("{{$isoTimestamp}}");
        const ri = Number(pm.variables.replaceIn("{{$randomInt}}"));
        console.log(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(guid), /^\d{10}$/.test(ts), !isNaN(Date.parse(iso)), ri >= 0 && ri <= 1000);
        console.log(pm.variables.replaceIn("{{$randomEmail}}"), pm.environment.replaceIn("{{e}} {{l}}"));
        pm.variables.set("self", "{{self}}x");
        console.log(pm.variables.replaceIn("{{self}}"));
      ''', scopes: layered());
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.console.map((l) => l.text), [
        'https://api.example.test/v1/users/l-only?x={{missing}}',
        'true true true true',
        r'{{$randomEmail}} e-only {{l}}',
        '{{self}}x',
      ]);
    });

    test('pm.info and pm.request snapshot', () {
      final r = engine.run(
        '''
        console.log(pm.info.eventName, pm.info.iteration, pm.info.iterationCount, pm.info.requestName);
        console.log(pm.request.method, pm.request.url.toString(), pm.request.url.getHost(), pm.request.url.getPath(), pm.request.url.query.get("q"));
        console.log(pm.request.headers.get("accept"), pm.request.body.raw, pm.request.url.protocol, pm.request.url.path.join("/"));
        ''',
        ScriptStage.preRequest,
        ScriptContext(
          scopes: ScriptScopes(),
          request: defaultRequest(method: 'POST'),
          requestName: 'Create item',
          iteration: 2,
          iterationCount: 5,
        ),
      );
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.console.map((l) => l.text), [
        'prerequest 2 5 Create item',
        'POST https://api.example.test/v1/items?page=2&q=a%20b api.example.test /v1/items a b',
        'application/json {"hello":"world"} https v1/items',
      ]);
    });

    test('pm.request is read-only; header mutation is reported as unsupported', () {
      expect(run('pm.request.method = "PUT"').error, contains('read only'));
      final r = run('pm.request.headers.add({key: "X", value: "1"})');
      expect(r.outcome, ScriptOutcome.unsupported);
      expect(r.unsupportedApis, ['pm.request.headers.add']);
    });
  });

  group('pre-request stage', () {
    test('the post-response API is unavailable', () {
      final r = run('pm.response.code', stage: ScriptStage.preRequest);
      expect(r.outcome, ScriptOutcome.runtimeError);
      expect(r.error, contains('pm.response is not available in pre-request scripts'));
      expect(out('try { pm.response.json() } catch (e) { console.log(e.name) }', stage: ScriptStage.preRequest), 'TypeError');
      final r2 = run('pm.test("t", () => pm.response.to.have.status(200))', stage: ScriptStage.preRequest);
      expect(r2.outcome, ScriptOutcome.completed);
      expect(r2.tests.single.status, ScriptTestStatus.error);
    });

    test('typical pre-request script: timestamp, signature-ish header value, variables', () {
      final r = run(r'''
        const ts = Math.floor(Date.now() / 1000);
        pm.variables.set("ts", String(ts));
        const payload = pm.request.method + "\n" + pm.request.url.getPathWithQuery() + "\n" + ts;
        pm.variables.set("sig", btoa(payload).replace(/=+$/, ""));
        if (!pm.environment.has("token")) console.warn("no token yet");
      ''', stage: ScriptStage.preRequest);
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.changes.local.keys, ['ts', 'sig']);
      expect(r.console.single.level, ScriptConsoleLevel.warn);
      expect(r.console.single.text, 'no token yet');
    });
  });

  group('console', () {
    test('levels and Node-like formatting', () {
      final r = run('''
        console.log("plain", 1, true, null, undefined, [1, "a"], { k: "v", "x-y": [1, { deep: { deeper: { deepest: 1 } } }] });
        console.info("info"); console.warn("warn"); console.error(new Error("bad")); console.debug("dbg");
        console.log(() => 1, function named() {}, /re/g, new Date(0));
      ''');
      expect(r.console.map((l) => l.level), [
        ScriptConsoleLevel.log,
        ScriptConsoleLevel.info,
        ScriptConsoleLevel.warn,
        ScriptConsoleLevel.error,
        ScriptConsoleLevel.log,
        ScriptConsoleLevel.log,
      ]);
      expect(r.console[0].text, "plain 1 true null undefined [ 1, 'a' ] { k: 'v', 'x-y': [ 1, { deep: [Object] } ] }");
      expect(r.console[3].text, 'Error: bad');
      expect(r.console[5].text, '[Function (anonymous)] [Function: named] /re/g 1970-01-01T00:00:00.000Z');
    });

    test('circular structures render as [Circular]', () {
      expect(out('const a = [1]; a.push(a); const o = { a }; o.self = o; console.log(a, o)'), '[ 1, [Circular] ] { a: [ 1, [Circular] ], self: [Circular] }');
    });
  });
}
