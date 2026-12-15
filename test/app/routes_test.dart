import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/app/registry/tool_registry.dart';
import 'package:devfriend/app/routes/app_pages.dart';
import 'package:devfriend/app/routes/app_routes.dart';

void main() {
  final registered = appRoutes().map((p) => p.name).toList();

  test('every PageNames route is registered exactly once', () {
    for (final name in PageNames.all) {
      expect(registered.where((r) => r == name).length, 1, reason: '$name must have exactly one GetPage');
    }
  });

  test('no GetPage is registered without a PageNames constant', () {
    for (final r in registered) {
      expect(PageNames.all, contains(r), reason: '$r is not declared in PageNames');
    }
  });

  test('every registry tool and module opens a registered route', () {
    for (final t in ToolRegistry.tools) {
      expect(registered, contains(t.route), reason: '${t.id} → ${t.route}');
    }
    for (final m in ToolRegistry.modules) {
      expect(registered, contains(m.route), reason: 'module ${m.id} → ${m.route}');
    }
  });
}
