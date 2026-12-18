import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/device_lab/touch_grid.dart';
import '../widgets/device_widgets.dart';

/// Touchscreen test: touched cells and simultaneous pointers, as reported by the touchscreen.
class TouchTestController extends GetxController {
  TouchGrid? grid;
  final version = 0.obs; // bumps on every change so Obx repaints
  Size _size = Size.zero;

  void layout(Size size) {
    if (size == _size && grid != null) return;
    _size = size;
    final (c, r) = TouchGrid.dimensionsFor(size.width, size.height);
    grid = TouchGrid(cols: c, rows: r);
    version.value++;
  }

  void down(PointerEvent e) {
    grid?.pointerDown(e.pointer);
    move(e);
  }

  void move(PointerEvent e) {
    final g = grid;
    if (g == null) return;
    g.mark(e.localPosition.dx, e.localPosition.dy, _size.width, _size.height);
    version.value++;
  }

  void up(PointerEvent e) {
    grid?.pointerUp(e.pointer);
    version.value++;
  }

  void reset() {
    grid?.reset();
    version.value++;
  }
}

class TouchTestBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(TouchTestController());
  }
}

class TouchTestView extends GetView<TouchTestController> {
  const TouchTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Touchscreen test',
      subtitle: 'Hardware tests · draw across every cell',
      scrollable: false,
      actions: [
        IconButton(tooltip: 'Reset grid', icon: const Icon(Icons.restart_alt_rounded), onPressed: controller.reset),
      ],
      // Not scrollable (drawing must not scroll the page): the info and result blocks get a bounded share of
      // the height and scroll internally, so the grid keeps most of the screen at large text sizes.
      body: LayoutBuilder(
        builder: (context, outer) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: outer.maxHeight * 0.22),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Obx(() {
                      controller.version.value;
                      final g = controller.grid;
                      final touched = g?.touched.length ?? 0;
                      final total = g?.total ?? 0;
                      return Semantics(
                        liveRegion: true,
                        child: Text(
                          'Touched $touched of $total cells · fingers now ${g?.activePointers ?? 0} · most at once ${g?.maxSimultaneous ?? 0}',
                          style: context.tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      );
                    }),
                    const SizedBox(height: 4),
                    Text(
                      'Shows what the touchscreen reported. This is not a calibration.',
                      style: context.tt.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (context, c) {
                  final size = Size(c.maxWidth, c.maxHeight);
                  WidgetsBinding.instance.addPostFrameCallback((_) => controller.layout(size));
                  final dev = context.df.module('DEV');
                  return Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: controller.down,
                    onPointerMove: controller.move,
                    onPointerUp: controller.up,
                    onPointerCancel: controller.up,
                    child: Obx(() {
                      controller.version.value;
                      return CustomPaint(
                        size: size,
                        painter: _GridPainter(
                          controller.grid,
                          filled: dev.fg.withValues(alpha: 0.55),
                          line: context.df.border,
                          background: context.df.surface,
                        ),
                      );
                    }),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: outer.maxHeight * 0.3),
              child: const SingleChildScrollView(
                child: ManualResultCard(
                  testId: 'touch',
                  title: 'Touchscreen',
                  question: 'Did every area you touched respond?',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter(this.grid, {required this.filled, required this.line, required this.background});
  final TouchGrid? grid;
  final Color filled;
  final Color line;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final g = grid;
    if (g == null) return;
    final cw = size.width / g.cols, ch = size.height / g.rows;
    final fill = Paint()..color = filled;
    for (final i in g.touched) {
      canvas.drawRect(Rect.fromLTWH((i % g.cols) * cw, (i ~/ g.cols) * ch, cw, ch), fill);
    }
    final p = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (var c = 0; c <= g.cols; c++) {
      canvas.drawLine(Offset(c * cw, 0), Offset(c * cw, size.height), p);
    }
    for (var r = 0; r <= g.rows; r++) {
      canvas.drawLine(Offset(0, r * ch), Offset(size.width, r * ch), p);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) => true;
}
