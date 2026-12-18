import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/ui_inspector/image_codec.dart';
import '../../../domain/ui_inspector/pixel_diff.dart';
import 'common.dart';

enum CompareMode {
  side('Side by side'),
  wipe('Wipe'),
  diff('Difference');

  const CompareMode(this.label);
  final String label;
}

class _Loaded {
  _Loaded(this.img, this.gpu);
  final RgbaImage img;
  final ui.Image gpu;
}

/// UI-08 / UI-S05 Screenshot comparison.
class CompareController extends GetxController {
  final baseline = Rxn<_Loaded>();
  final current = Rxn<_Loaded>();
  final alignment = Rxn<DiffAlignment>();
  final mode = CompareMode.side.obs;
  final wipe = 0.5.obs;
  final threshold = 0.obs;
  final loading = false.obs;
  final running = false.obs;
  final progress = 0.0.obs;
  final result = Rxn<DiffResult>();
  final maskImage = Rxn<ui.Image>();
  final error = RxnString();
  DiffJob? _job;

  bool get bothLoaded => baseline.value != null && current.value != null;
  bool get sameSize => bothLoaded && baseline.value!.img.width == current.value!.img.width && baseline.value!.img.height == current.value!.img.height;

  /// Effective alignment: same size compares 1:1; different sizes need an explicit user choice.
  DiffAlignment? get effectiveAlignment => sameSize ? DiffAlignment.exact : alignment.value;

  @override
  void onClose() {
    _job?.cancel();
    baseline.value?.gpu.dispose();
    current.value?.gpu.dispose();
    maskImage.value?.dispose();
    super.onClose();
  }

  void _invalidate() {
    result.value = null;
    maskImage.value?.dispose();
    maskImage.value = null;
  }

  Future<void> pick({required bool isBaseline}) async {
    try {
      final picked = await ImageInput.pick();
      if (picked == null) return;
      loading.value = true;
      error.value = null;
      final img = await ImageCodec.decode(picked.bytes, name: picked.name);
      final gpu = await ImageInput.toUiImage(img.width, img.height, img.rgba);
      setImage(isBaseline: isBaseline, img: img, gpu: gpu);
    } catch (e) {
      Logger.logs('compare pick: $e');
      error.value = ImageInput.errorText(e);
    } finally {
      loading.value = false;
    }
  }

  void setImage({required bool isBaseline, required RgbaImage img, required ui.Image gpu}) {
    _job?.cancel();
    final slot = isBaseline ? baseline : current;
    slot.value?.gpu.dispose();
    slot.value = _Loaded(img, gpu);
    alignment.value = null; // a new pair needs a new explicit decision
    _invalidate();
  }

  void setAlignment(DiffAlignment a) {
    alignment.value = a;
    _invalidate();
  }

  void setThreshold(int t) {
    threshold.value = t;
    _invalidate();
  }

  Future<void> run() async {
    final a = baseline.value, b = current.value, al = effectiveAlignment;
    if (a == null || b == null || al == null) return;
    _invalidate();
    error.value = null;
    running.value = true;
    progress.value = 0;
    final job = PixelDiff.start(a.img, b.img, alignment: al, threshold: threshold.value);
    _job = job;
    final sub = job.progress.listen((p) => progress.value = p);
    try {
      final r = await job.result;
      result.value = r;
      maskImage.value = await ImageInput.toUiImage(r.width, r.height, r.mask);
    } on DiffCancelled {
      error.value = 'Comparison cancelled.';
    } catch (e) {
      Logger.logs('compare run: $e');
      error.value = e is DiffException ? e.message : 'The comparison failed.';
    } finally {
      await sub.cancel();
      running.value = false;
      if (identical(_job, job)) _job = null;
    }
  }

  void cancel() => _job?.cancel();

  String summary() => result.value!.summary(
        baseline: '${baseline.value!.img.name} (${baseline.value!.img.dimensions})',
        current: '${current.value!.img.name} (${current.value!.img.dimensions})',
      );

  Future<void> exportMask() async {
    final r = result.value;
    if (r == null) return;
    try {
      final png = await ImageCodec.encodePng(r.width, r.height, r.mask);
      await DfFeedback.shareBytes(png, 'devfriend-difference-${r.width}x${r.height}.png', mime: 'image/png');
    } catch (e) {
      Logger.logs('exportMask: $e');
      DfFeedback.toast('Could not export the difference image', error: true);
    }
  }
}

class CompareBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(CompareController.new);
}

class CompareView extends GetView<CompareController> {
  const CompareView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Compare screenshots',
      toolId: 'ui.compare',
      body: Obx(() {
        final a = controller.baseline.value, b = controller.current.value;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          DfCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Choose two screenshots', style: context.tt.titleMedium),
              const SizedBox(height: 8),
              _Slot(label: 'Baseline', loaded: a, onPick: () => controller.pick(isBaseline: true)),
              const SizedBox(height: 8),
              _Slot(label: 'Current', loaded: b, onPick: () => controller.pick(isBaseline: false)),
              if (controller.loading.value) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
            ]),
          ),
          if (controller.error.value != null) ...[const SizedBox(height: 8), DfBanner(controller.error.value!, tone: DfTone.warning)],
          if (!controller.bothLoaded)
            const DfEmptyState(icon: Icons.compare_rounded, title: 'Two images needed', message: 'Pick a baseline and a current screenshot (PNG or JPEG). Nothing is uploaded; originals are not modified.')
          else ...[
            const SizedBox(height: 12),
            if (!controller.sameSize) _AlignmentCard(c: controller),
            if (controller.effectiveAlignment != null) ...[
              const SizedBox(height: 12),
              DfChoiceChips<CompareMode>(values: CompareMode.values, selected: controller.mode.value, label: (m) => m.label, onSelected: (m) => controller.mode.value = m),
              const SizedBox(height: 12),
              switch (controller.mode.value) {
                CompareMode.side => _SideBySide(c: controller),
                CompareMode.wipe => _Wipe(c: controller),
                CompareMode.diff => _Difference(c: controller),
              },
            ],
          ],
        ]);
      }),
    );
  }
}

class _Slot extends StatelessWidget {
  const _Slot({required this.label, required this.loaded, required this.onPick});
  final String label;
  final _Loaded? loaded;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final l = loaded;
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: context.tt.titleSmall),
          Text(l == null ? 'Not selected' : '${l.img.name} · ${l.img.dimensions}', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
        ]),
      ),
      OutlinedButton(onPressed: onPick, child: Text(l == null ? 'Choose' : 'Change')),
    ]);
  }
}

class _AlignmentCard extends StatelessWidget {
  const _AlignmentCard({required this.c});
  final CompareController c;

  @override
  Widget build(BuildContext context) {
    final a = c.baseline.value!.img, b = c.current.value!.img;
    return DfCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DfBanner('The images have different sizes (${a.dimensions} vs ${b.dimensions}). Choose how to align them; the choice is recorded with the result.', tone: DfTone.warning, title: 'Alignment needed'),
        const SizedBox(height: 8),
        RadioGroup<DiffAlignment>(
          groupValue: c.alignment.value,
          onChanged: (v) {
            if (v != null) c.setAlignment(v);
          },
          child: Column(children: [
            for (final al in [DiffAlignment.cropTopLeft, DiffAlignment.scaleToBaseline])
              RadioListTile<DiffAlignment>(
                contentPadding: EdgeInsets.zero,
                value: al,
                title: Text(al.label),
                subtitle: Text(al == DiffAlignment.cropTopLeft
                    ? 'Compares ${math.min(a.width, b.width)} × ${math.min(a.height, b.height)} px from the top-left; the rest is excluded.'
                    : 'Resizes the current image to ${a.width} × ${a.height} px; resampling itself creates small differences.'),
              ),
          ]),
        ),
      ]),
    );
  }
}

/// Source rectangles for the chosen alignment (same rule as the pixel diff).
(Rect, Rect) _srcRects(CompareController c) {
  final a = c.baseline.value!.img, b = c.current.value!.img;
  if (c.effectiveAlignment == DiffAlignment.cropTopLeft) {
    final w = math.min(a.width, b.width).toDouble(), h = math.min(a.height, b.height).toDouble();
    return (Rect.fromLTWH(0, 0, w, h), Rect.fromLTWH(0, 0, w, h));
  }
  return (Rect.fromLTWH(0, 0, a.width.toDouble(), a.height.toDouble()), Rect.fromLTWH(0, 0, b.width.toDouble(), b.height.toDouble()));
}

class _SideBySide extends StatelessWidget {
  const _SideBySide({required this.c});
  final CompareController c;

  @override
  Widget build(BuildContext context) {
    final (sa, sb) = _srcRects(c);
    Widget pane(String label, ui.Image img, Rect src) => Expanded(
          child: Column(children: [
            Text(label, style: context.tt.labelMedium),
            const SizedBox(height: 4),
            AspectRatio(
              aspectRatio: src.width / src.height,
              child: Semantics(label: '$label screenshot', child: CustomPaint(painter: _ImagePainter(img, src, context.df.border))),
            ),
          ]),
        );
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      pane('Baseline', c.baseline.value!.gpu, sa),
      const SizedBox(width: 8),
      pane('Current', c.current.value!.gpu, sb),
    ]);
  }
}

class _Wipe extends StatelessWidget {
  const _Wipe({required this.c});
  final CompareController c;

  @override
  Widget build(BuildContext context) {
    final (sa, sb) = _srcRects(c);
    return Obx(() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
        child: AspectRatio(
          aspectRatio: sa.width / sa.height,
          child: Semantics(
            label: 'Wipe view, ${(c.wipe.value * 100).round()}% current',
            child: CustomPaint(painter: _WipePainter(c.baseline.value!.gpu, sa, c.current.value!.gpu, sb, c.wipe.value, context.cs.primary)),
          ),
        ),
      ),
      DfSliderField(label: 'Reveal current', value: (c.wipe.value * 100).roundToDouble(), min: 0, max: 100, unit: '%', onChanged: (v) => c.wipe.value = v / 100),
      Text('Left of the line: current. Right: baseline.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
    ]));
  }
}

class _Difference extends StatelessWidget {
  const _Difference({required this.c});
  final CompareController c;

  @override
  Widget build(BuildContext context) => Obx(() => _build(context));

  Widget _build(BuildContext context) {
    final r = c.result.value;
    final mask = c.maskImage.value;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DfSliderField(label: 'Threshold (channel difference)', value: c.threshold.value.toDouble(), min: 0, max: 255, divisions: 255, onChanged: (v) => c.setThreshold(v.round())),
      Text(c.threshold.value == 0 ? 'Exact: any channel difference counts.' : 'Pixels differ when any RGBA channel differs by more than ${c.threshold.value}.',
          style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
      const SizedBox(height: 8),
      if (c.running.value) ...[
        Semantics(label: 'Comparing, ${(c.progress.value * 100).round()} percent', child: LinearProgressIndicator(value: c.progress.value)),
        const SizedBox(height: 4),
        Text('Comparing… ${(c.progress.value * 100).round()}%', style: context.tt.bodySmall),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: c.cancel, icon: const Icon(Icons.close_rounded), label: const Text('Cancel')),
      ] else
        FilledButton.icon(onPressed: c.run, icon: const Icon(Icons.difference_rounded), label: Text(r == null ? 'Run pixel comparison' : 'Run again')),
      if (r != null) ...[
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: DfStatTile(label: 'Differing pixels', value: '${r.differing}', caption: 'of ${r.total}')),
          const SizedBox(width: 8),
          Expanded(child: DfStatTile(label: 'Share of region', value: r.percentLabel, caption: '${r.width} × ${r.height} px')),
        ]),
        const SizedBox(height: 8),
        Text('Alignment: ${r.alignment.label}. ${r.transformNote}', style: context.tt.bodySmall),
        if (mask != null) ...[
          const SizedBox(height: 8),
          AspectRatio(
            aspectRatio: r.width / r.height,
            child: Semantics(
              label: 'Difference mask: differing pixels highlighted',
              child: CustomPaint(painter: _ImagePainter(mask, Rect.fromLTWH(0, 0, r.width.toDouble(), r.height.toDouble()), context.df.border)),
            ),
          ),
          Text('Highlighted: differing pixels. Grey: unchanged baseline.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
        ],
        const SizedBox(height: 8),
        DfOutputActions(
          onCopy: () => DfFeedback.copy(c.summary(), what: 'Comparison summary'),
          onShare: c.exportMask,
        ),
        const SizedBox(height: 8),
        const DfBanner('A pixel difference shows where images differ; it is not structural UI regression coverage.', tone: DfTone.info),
      ],
    ]);
  }
}

class _ImagePainter extends CustomPainter {
  _ImagePainter(this.img, this.src, this.border);
  final ui.Image img;
  final Rect src;
  final Color border;

  @override
  void paint(Canvas canvas, Size size) {
    final dst = Offset.zero & size;
    canvas.drawImageRect(img, src, dst, Paint()..filterQuality = FilterQuality.medium);
    canvas.drawRect(dst, Paint()
      ..style = PaintingStyle.stroke
      ..color = border);
  }

  @override
  bool shouldRepaint(_ImagePainter old) => old.img != img || old.src != src;
}

class _WipePainter extends CustomPainter {
  _WipePainter(this.a, this.sa, this.b, this.sb, this.fraction, this.line);
  final ui.Image a;
  final Rect sa;
  final ui.Image b;
  final Rect sb;
  final double fraction;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    final dst = Offset.zero & size;
    final p = Paint()..filterQuality = FilterQuality.medium;
    canvas.drawImageRect(a, sa, dst, p);
    final x = size.width * fraction;
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, x, size.height));
    canvas.drawImageRect(b, sb, dst, p);
    canvas.restore();
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), Paint()
      ..color = line
      ..strokeWidth = 3);
    canvas.drawCircle(Offset(x, size.height / 2), 10, Paint()..color = line);
  }

  @override
  bool shouldRepaint(_WipePainter old) => old.fraction != fraction || old.a != a || old.b != b || old.sa != sa || old.sb != sb;
}
