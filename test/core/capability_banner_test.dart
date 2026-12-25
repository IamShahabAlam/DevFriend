import 'package:devfriend/app/config/app_theme.dart';
import 'package:devfriend/app/utils/custom_widgets/df_components.dart';
import 'package:devfriend/domain/platform/capability.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const cap = Capability(CapabilityStatus.setupRequired, reason: 'Needs setup', action: 'Allow VPN');

  Future<void> show(WidgetTester tester, VoidCallback? onAction) =>
      tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: Scaffold(body: DfCapabilityBanner(cap, onAction: onAction))));

  testWidgets('a capability banner never shows an action that cannot be pressed', (tester) async {
    await show(tester, null);
    expect(find.text('Needs setup'), findsOneWidget);
    expect(find.text('Allow VPN'), findsNothing);

    var taps = 0;
    await show(tester, () => taps++);
    await tester.tap(find.text('Allow VPN'));
    expect(taps, 1);
  });
}
