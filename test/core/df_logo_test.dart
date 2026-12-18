import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/app/config/app_theme.dart';
import 'package:devfriend/app/utils/custom_widgets/df_logo.dart';

String _assetOf(WidgetTester tester, Finder f) => ((tester.widget<SvgPicture>(f).bytesLoader) as SvgAssetLoader).assetName;

Future<void> _pumpLogos(WidgetTester tester, ThemeData theme) async {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: theme,
    home: const Scaffold(
      body: Column(children: [DfLogo(size: 44), SizedBox(height: 16), DfLogoLockup(maxWidth: 400)]),
    ),
  ));
  // Let flutter_svg load and parse the real asset files outside fake async, then draw them.
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pump();
}

void main() {
  test('brand assets are bundled and are SVG documents', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final a in [DfBrand.mark, DfBrand.stackedLight, DfBrand.stackedDark]) {
      expect(await rootBundle.loadString(a), startsWith('<svg'), reason: a);
    }
  });

  testWidgets('light theme shows the main mark and the light lockup', (tester) async {
    await _pumpLogos(tester, AppTheme.light());
    final svgs = find.byType(SvgPicture);
    expect(svgs, findsNWidgets(2));
    expect(_assetOf(tester, svgs.first), DfBrand.mark);
    expect(_assetOf(tester, svgs.last), DfBrand.stackedLight);
    expect(find.bySemanticsLabel('DevFriend logo'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark theme keeps the main mark and switches the lockup to dark', (tester) async {
    await _pumpLogos(tester, AppTheme.dark());
    final svgs = find.byType(SvgPicture);
    expect(_assetOf(tester, svgs.first), DfBrand.mark);
    expect(_assetOf(tester, svgs.last), DfBrand.stackedDark);
    expect(tester.takeException(), isNull);
  });

  testWidgets('lockup shrinks to fit a 320 px screen', (tester) async {
    await _pumpLogos(tester, AppTheme.light());
    final size = tester.getSize(find.byType(DfLogoLockup));
    expect(size.width, lessThanOrEqualTo(320));
    expect(size.width / size.height, closeTo(DfBrand.stackedAspectRatio, 0.01));
    expect(tester.takeException(), isNull);
  });
}
