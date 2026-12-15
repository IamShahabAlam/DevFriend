import 'package:devfriend/features/api_lab/scripting/variable_template.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String? Function(String) from(Map<String, String> m) => (k) => m[k];

  test('replaces known placeholders and keeps unknown ones verbatim', () {
    expect(replaceVariables('{{a}}-{{b}}-{{ c }}', from({'a': '1', 'b': ''})), '1--{{ c }}');
    expect(replaceVariables('no placeholders', from({})), 'no placeholders');
    expect(replaceVariables('{{a}', from({'a': '1'})), '{{a}');
  });

  test('resolves recursively up to depth 10 and stops on cycles', () {
    final vars = {for (var i = 0; i < 15; i++) 'v$i': '{{v${i + 1}}}', 'v15': 'end'};
    expect(replaceVariables('{{v5}}', from(vars)), 'end');
    expect(replaceVariables('{{v0}}', from(vars)), '{{v11}}');
    expect(replaceVariables('{{a}}', from({'a': 'x{{b}}', 'b': 'y{{a}}'})), 'xy{{a}}');
    expect(replaceVariables('{{self}}', from({'self': '{{self}}'})), '{{self}}');
  });

  test('dynamic variables', () {
    final uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
    expect(uuid.hasMatch(replaceVariables(r'{{$guid}}', from({}))), isTrue);
    expect(uuid.hasMatch(replaceVariables(r'{{$randomUUID}}', from({}))), isTrue);
    expect(replaceVariables(r'{{$guid}}', from({})), isNot(replaceVariables(r'{{$guid}}', from({}))));
    final now = DateTime.utc(2024, 1, 2, 3, 4, 5);
    expect(dynamicVariable(r'$timestamp', now: now), '1704164645');
    expect(dynamicVariable(r'$isoTimestamp', now: now), '2024-01-02T03:04:05.000Z');
    for (var i = 0; i < 200; i++) {
      final n = int.parse(dynamicVariable(r'$randomInt')!);
      expect(n, inInclusiveRange(0, 1000));
    }
    expect(dynamicVariable(r'$randomEmail'), isNull);
    expect(replaceVariables(r'{{$randomEmail}}', from({})), r'{{$randomEmail}}');
    expect(supportedDynamicVariables, {r'$guid', r'$timestamp', r'$isoTimestamp', r'$randomInt', r'$randomUUID'});
  });

  test('exponential expansion is bounded', () {
    final vars = {'a': '{{b}}{{b}}{{b}}{{b}}', 'b': '{{c}}{{c}}{{c}}{{c}}', 'c': '{{d}}{{d}}{{d}}{{d}}', 'd': 'x' * 1000};
    expect(() => replaceVariables('{{a}}', from(vars), maxLength: 10000), throwsA(isA<TemplateTooLong>()));
    expect(replaceVariables('{{a}}', from(vars)).length, 64000);
  });
}
