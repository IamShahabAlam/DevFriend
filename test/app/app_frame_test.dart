import 'package:devfriend/presentation/general/app_frame/app_frame.dart';
import 'package:devfriend/presentation/general/splash/splash_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  testWidgets('splash plays over Home on start, then removes itself', (tester) async {
    final env = await pumpApp(tester, showSplash: true);
    expect(find.byType(SplashOverlay), findsOneWidget);
    expect(find.text('DevFriend'), findsWidgets);
    await tester.pump(SplashOverlay.duration ~/ 2);
    expect(find.byType(SplashOverlay), findsOneWidget);
    await tester.pump(SplashOverlay.duration);
    await tester.pump();
    expect(find.byType(SplashOverlay), findsNothing);
    expect(find.text('Quick actions'), findsOneWidget);
    await env.dispose();
  });

  testWidgets('splash fits at 320 px wide and 200% text', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(MaterialApp(home: SplashOverlay(onDone: () {})));
    for (var i = 0; i < 10; i++) {
      await tester.pump(SplashOverlay.duration ~/ 10);
    }
    expect(tester.takeException(), isNull);
  });

  group('tap outside a text field', () {
    Future<FocusNode> pumpField(WidgetTester tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => AppFrame(showSplash: false, child: child!),
        home: Scaffold(
          body: ListView(children: [
            TextField(focusNode: node),
            const SizedBox(height: 300, child: Center(child: Text('outside'))),
            const SizedBox(height: 1200),
          ]),
        ),
      ));
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(node.hasFocus, isTrue);
      return node;
    }

    testWidgets('a tap unfocuses it and closes the keyboard', (tester) async {
      final node = await pumpField(tester);
      await tester.tap(find.text('outside'));
      await tester.pump();
      expect(node.hasFocus, isFalse);
    });

    testWidgets('a drag (scrolling) keeps the focus', (tester) async {
      final node = await pumpField(tester);
      await tester.drag(find.text('outside'), const Offset(0, -200));
      await tester.pump();
      expect(node.hasFocus, isTrue);
    });
  });
}
