import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../widgets/device_widgets.dart';

/// Test pattern: pure RGB colours are test data (not theme colours).
class DisplayPattern {
  const DisplayPattern(this.name, this.r, this.g, this.b);
  final String name;
  final int r, g, b;
  Color get color => Color.fromARGB(255, r, g, b);
  bool get dark => (r * 299 + g * 587 + b * 114) / 1000 < 128;

  static const all = [
    DisplayPattern('Red', 255, 0, 0),
    DisplayPattern('Green', 0, 255, 0),
    DisplayPattern('Blue', 0, 0, 255),
    DisplayPattern('White', 255, 255, 255),
    DisplayPattern('Black', 0, 0, 0),
    DisplayPattern('Gray 50%', 128, 128, 128),
  ];
}

class DisplayTestController extends GetxController {
  final running = false.obs;
  final index = 0.obs;

  DisplayPattern get pattern => DisplayPattern.all[index.value];

  void start() {
    index.value = 0;
    running.value = true;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void next() {
    if (index.value >= DisplayPattern.all.length - 1) {
      stop();
    } else {
      index.value++;
    }
  }

  void previous() {
    if (index.value > 0) index.value--;
  }

  void stop() {
    running.value = false;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  @override
  void onClose() {
    if (running.value) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.onClose();
  }
}

class DisplayTestBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(DisplayTestController());
  }
}

class DisplayTestView extends GetView<DisplayTestController> {
  const DisplayTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      if (controller.running.value) return _FullScreen(controller: controller);
      return DfPage(
        title: 'Display colors',
        subtitle: 'Hardware tests · dead pixels & uniformity',
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const DfBanner(
              'Shows full-screen red, green, blue, white, black and gray. Look for pixels that stay dark, bright or a different colour. '
              'Tap the screen for the next colour; use the Exit button (top right) or Back to stop at any time.',
            ),
            const SizedBox(height: 16),
            FilledButton.icon(onPressed: controller.start, icon: const Icon(Icons.play_arrow_rounded), label: const Text('Start color patterns')),
            const SizedBox(height: 16),
            const ManualResultCard(testId: 'display', title: 'Display colors', question: 'Did every color look even, without stuck or dead pixels?'),
          ],
        ),
      );
    });
  }
}

class _FullScreen extends StatelessWidget {
  const _FullScreen({required this.controller});
  final DisplayTestController controller;

  // Its own Obx: the parent Obx only tracks `running`, so without this a tap advanced the index but
  // the screen kept showing the first colour until the last tap ended the test.
  @override
  Widget build(BuildContext context) => Obx(() => _pattern(context));

  Widget _pattern(BuildContext context) {
    final p = controller.pattern;
    final fg = p.dark ? Colors.white : Colors.black;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) controller.stop();
      },
      child: Scaffold(
        backgroundColor: p.color,
        body: Stack(
          children: [
            Positioned.fill(
              child: Semantics(
                button: true,
                label: '${p.name} test pattern. Tap for the next color',
                child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: controller.next),
              ),
            ),
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Material(
                    color: (p.dark ? Colors.black : Colors.white).withValues(alpha: 0.35),
                    shape: StadiumBorder(side: BorderSide(color: fg.withValues(alpha: 0.6))),
                    child: InkWell(
                      customBorder: const StadiumBorder(),
                      onTap: controller.stop,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: DfTokens.minTouch, minWidth: DfTokens.minTouch),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.close_rounded, color: fg, semanticLabel: 'Exit display test'),
                            const SizedBox(width: 6),
                            Text('Exit · ${p.name} ${controller.index.value + 1}/${DisplayPattern.all.length}', style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
