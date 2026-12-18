import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/ui_inspector/annotation_model.dart';
import '../../../domain/ui_inspector/image_codec.dart';
import '../../../domain/ui_inspector/measure_math.dart';
import 'common.dart';

/// UI-09 / UI-S06 Annotation editor. Marks live in image pixels; the original is never modified and the
/// export is a flattened, re-encoded PNG copy (no metadata).
class AnnotateController extends GetxController {
  final tool = AnnotTool.rectangle.obs;
  final color = Colors.red.toARGB32().obs;
  final loading = false.obs;
  final exporting = false.obs;
  final error = RxnString();
  final rev = 0.obs;

  RgbaImage? image;
  ui.Image? gpu;
  AnnotationDoc? doc;
  Annotation? draft;
  final transform = ViewTransform();
  double _vw = 0, _vh = 0;

  static final colors = <(Color, String)>[(Colors.red, 'Red'), (Colors.amber, 'Yellow'), (Colors.blue, 'Blue'), (Colors.green, 'Green'), (Colors.black, 'Black'), (Colors.white, 'White')];

  double get stroke => image == null ? 4 : math.max(3, math.min(image!.width, image!.height) / 180).roundToDouble();

  @override
  void onClose() {
    gpu?.dispose();
    super.onClose();
  }

  void changed() => rev.value++;

  void setViewport(double w, double h) {
    if ((w - _vw).abs() < 0.5 && (h - _vh).abs() < 0.5) return;
    _vw = w;
    _vh = h;
    final im = image;
    if (im != null) transform.fit(im.width.toDouble(), im.height.toDouble(), w, h);
  }

  Future<void> open() async {
    try {
      final picked = await ImageInput.pick();
      if (picked == null) return;
      loading.value = true;
      error.value = null;
      final img = await ImageCodec.decode(picked.bytes, name: picked.name);
      final g = await ImageInput.toUiImage(img.width, img.height, img.rgba);
      setImage(img, g);
    } catch (e) {
      Logger.logs('annotate open: $e');
      error.value = ImageInput.errorText(e);
    } finally {
      loading.value = false;
    }
  }

  void setImage(RgbaImage img, ui.Image g) {
    gpu?.dispose();
    image = img;
    gpu = g;
    doc = AnnotationDoc(img.width, img.height);
    draft = null;
    if (_vw > 0) transform.fit(img.width.toDouble(), img.height.toDouble(), _vw, _vh);
    changed();
  }

  Pt _clamp(Pt p) => Pt(p.x.clamp(0, image!.width).toDouble(), p.y.clamp(0, image!.height).toDouble());

  void dragStart(Offset v) {
    if (doc == null || tool.value == AnnotTool.text) return;
    final p = _clamp(transform.toImage(Pt(v.dx, v.dy)));
    final t = tool.value;
    draft = Annotation(tool: t, points: [p, p], color: _colorFor(t), stroke: t == AnnotTool.highlighter ? stroke * 4 : stroke);
    changed();
  }

  void dragUpdate(Offset v) {
    final d = draft;
    if (d == null) return;
    final p = _clamp(transform.toImage(Pt(v.dx, v.dy)));
    draft = Annotation(tool: d.tool, points: d.tool == AnnotTool.highlighter ? [...d.points, p] : [d.start, p], color: d.color, stroke: d.stroke);
    changed();
  }

  void dragEnd() {
    final d = draft;
    draft = null;
    if (d != null && doc != null) {
      final (l, t, r, b) = d.bounds;
      if ((r - l) >= 2 || (b - t) >= 2) doc!.add(d);
    }
    changed();
  }

  int _colorFor(AnnotTool t) => switch (t) {
        AnnotTool.redact => Colors.black.toARGB32(),
        AnnotTool.highlighter => (color.value & 0x00FFFFFF) | 0x66000000,
        _ => color.value,
      };

  Future<void> addText(BuildContext context, Offset v) async {
    if (doc == null) return;
    final p = _clamp(transform.toImage(Pt(v.dx, v.dy)));
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add label'),
        content: TextField(controller: ctrl, autofocus: true, maxLength: 80, decoration: const InputDecoration(labelText: 'Text')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Add')),
        ],
      ),
    );
    ctrl.dispose();
    if (text == null || text.trim().isEmpty) return;
    doc!.add(Annotation(tool: AnnotTool.text, points: [p], color: color.value, stroke: stroke, text: text.trim()));
    changed();
  }

  void undo() {
    doc?.undo();
    changed();
  }

  void redo() {
    doc?.redo();
    changed();
  }

  Future<void> clear() async {
    if (doc == null || doc!.isEmpty) return;
    final ok = await DfFeedback.confirm('Clear all marks?', 'You can undo this.', confirm: 'Clear');
    if (!ok) return;
    doc!.clear();
    changed();
  }

  void removeCrop() {
    doc?.setCrop(null);
    changed();
  }

  /// Renders the flattened copy at full resolution (crop applied) and encodes it as PNG.
  Future<Uint8List?> render() async {
    final d = doc, g = gpu;
    if (d == null || g == null) return null;
    final (w, h) = d.outputSize;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    final crop = d.crop;
    if (crop != null) canvas.translate(-crop.left.toDouble(), -crop.top.toDouble());
    paintMarkup(canvas, g, d.items, ViewTransform(), includeCropShade: false);
    final picture = rec.endRecording();
    final out = await picture.toImage(w, h);
    picture.dispose();
    final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
    out.dispose();
    return bytes?.buffer.asUint8List();
  }

  Future<void> export(BuildContext context) async {
    exporting.value = true;
    Uint8List? png;
    try {
      png = await render();
    } catch (e) {
      Logger.logs('annotate render: $e');
    } finally {
      exporting.value = false;
    }
    if (png == null) {
      DfFeedback.toast('The annotated copy could not be created', error: true);
      return;
    }
    if (!context.mounted) return;
    final name = 'devfriend-annotated-${DateTime.now().toUtc().millisecondsSinceEpoch}.png';
    final bytes = png;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Preview annotated copy'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ConstrainedBox(constraints: const BoxConstraints(maxHeight: 360), child: Image.memory(bytes, fit: BoxFit.contain, semanticLabel: 'Annotated copy preview')),
            const SizedBox(height: 8),
            Text('${doc!.outputSize.$1} × ${doc!.outputSize.$2} px PNG, ${(bytes.length / 1024).toStringAsFixed(0)} KB. Re-encoded without metadata. The original file is unchanged.', style: ctx.tt.bodySmall),
            if (doc!.hasBlur) ...[const SizedBox(height: 8), const DfBanner('This copy contains blur. Blur can sometimes be reversed; use Redact for sensitive details.', tone: DfTone.warning)],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          TextButton(
            onPressed: () async {
              try {
                final path = await FilePicker.platform.saveFile(fileName: name, type: FileType.custom, allowedExtensions: const ['png'], bytes: bytes);
                if (path != null) DfFeedback.toast('Saved');
              } catch (e) {
                Logger.logs('annotate save: $e');
                DfFeedback.toast('Could not save the file', error: true);
              }
            },
            child: const Text('Save'),
          ),
          FilledButton(onPressed: () => DfFeedback.shareBytes(bytes, name, mime: 'image/png'), child: const Text('Share')),
        ],
      ),
    );
  }
}

/// Draws the image and marks. [t] maps image px to canvas px (identity for export).
void paintMarkup(Canvas canvas, ui.Image img, List<Annotation> items, ViewTransform t, {Annotation? draft, CropRect? crop, bool includeCropShade = true}) {
  Offset v(Pt p) {
    final q = t.toView(p);
    return Offset(q.x, q.y);
  }

  final full = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
  final dstImg = Rect.fromPoints(v(const Pt(0, 0)), v(Pt(img.width.toDouble(), img.height.toDouble())));
  canvas.drawImageRect(img, full, dstImg, Paint()..filterQuality = FilterQuality.medium);
  for (final a in [...items, ?draft]) {
    final s = a.stroke * t.scale;
    final color = Color(a.color);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final (l, tp, r, b) = a.bounds;
    final rect = Rect.fromPoints(v(Pt(l, tp)), v(Pt(r, b)));
    switch (a.tool) {
      case AnnotTool.rectangle:
        canvas.drawRect(rect, stroke);
      case AnnotTool.circle:
        canvas.drawOval(rect, stroke);
      case AnnotTool.arrow:
        final p1 = v(a.start), p2 = v(a.end);
        canvas.drawLine(p1, p2, stroke);
        final ang = math.atan2(p2.dy - p1.dy, p2.dx - p1.dx);
        final head = math.max(10.0, s * 4);
        for (final da in [math.pi * 0.85, -math.pi * 0.85]) {
          canvas.drawLine(p2, p2 + Offset(math.cos(ang + da) * head, math.sin(ang + da) * head), stroke);
        }
      case AnnotTool.highlighter:
        final path = Path()..moveTo(v(a.points.first).dx, v(a.points.first).dy);
        for (final p in a.points.skip(1)) {
          path.lineTo(v(p).dx, v(p).dy);
        }
        canvas.drawPath(path, stroke..blendMode = BlendMode.multiply);
      case AnnotTool.redact:
        canvas.drawRect(rect, Paint()..color = Colors.black); // opaque: replaces the pixels in the export
      case AnnotTool.blur:
        canvas.save();
        canvas.clipRect(rect);
        final sigma = math.max(4.0, 12 * t.scale);
        canvas.drawImageRect(img, full, dstImg, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp));
        canvas.restore();
      case AnnotTool.text:
        final tpaint = TextPainter(
          text: TextSpan(text: a.text ?? '', style: TextStyle(color: color, fontSize: a.stroke * 5 * t.scale, fontWeight: FontWeight.w700, shadows: const [Shadow(blurRadius: 3)])),
          textDirection: TextDirection.ltr,
        )..layout();
        tpaint.paint(canvas, v(a.start));
      case AnnotTool.crop:
        canvas.drawRect(rect, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white);
    }
  }
  if (includeCropShade && crop != null) {
    final cr = Rect.fromPoints(v(Pt(crop.left.toDouble(), crop.top.toDouble())), v(Pt(crop.right.toDouble(), crop.bottom.toDouble())));
    final shade = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(dstImg)
      ..addRect(cr);
    canvas.drawPath(shade, Paint()..color = Colors.black54);
    canvas.drawRect(cr, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = Colors.white);
  }
}

class AnnotateBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(AnnotateController.new);
}

class AnnotateView extends GetView<AnnotateController> {
  const AnnotateView({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      controller.rev.value;
      final doc = controller.doc;
      final t = controller.tool.value;
      return DfPage(
        title: 'Annotate screenshot',
        toolId: 'ui.annotate',
        scrollable: false,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        actions: [
          if (doc != null) ...[
            IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo_rounded), onPressed: doc.canUndo ? controller.undo : null),
            IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo_rounded), onPressed: doc.canRedo ? controller.redo : null),
          ],
        ],
        bottom: doc == null
            ? null
            : DfPrimaryBar(children: [
                OutlinedButton.icon(onPressed: controller.open, icon: const Icon(Icons.image_search_rounded), label: const Text('Open')),
                FilledButton.icon(
                  onPressed: controller.exporting.value ? null : () => controller.export(context),
                  icon: controller.exporting.value ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.ios_share_rounded),
                  label: const Text('Export copy'),
                ),
              ]),
        body: doc == null
            ? SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (controller.error.value != null) DfBanner(controller.error.value!, tone: DfTone.error, title: 'Could not open the image'),
                  if (controller.loading.value)
                    const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
                  else
                    DfEmptyState(
                      icon: Icons.draw_outlined,
                      title: 'Annotate a screenshot',
                      message: 'Arrows, boxes, circles, labels, highlighter, redaction and crop. You export a flattened copy; the original is never changed.',
                      action: 'Open screenshot',
                      onAction: controller.open,
                    ),
                ]),
              )
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                DfChoiceChips<AnnotTool>(values: AnnotTool.values, selected: t, label: (x) => x.label, onSelected: (x) => controller.tool.value = x),
                const SizedBox(height: 6),
                if (t == AnnotTool.blur)
                  const DfBanner('Blur is a visual effect, not secure redaction: blurred text can sometimes be recovered. Use Redact for sensitive details.', tone: DfTone.warning)
                else if (t == AnnotTool.redact)
                  const DfBanner('Redact draws an opaque box; the hidden pixels are replaced in the exported copy.', tone: DfTone.info)
                else if (t != AnnotTool.crop)
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: [
                      for (final c in AnnotateController.colors)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            label: Text(c.$2),
                            avatar: CircleAvatar(backgroundColor: c.$1, radius: 8),
                            selected: controller.color.value == c.$1.toARGB32(),
                            onSelected: (_) => controller.color.value = c.$1.toARGB32(),
                          ),
                        ),
                    ]),
                  )
                else
                  Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                    Text(doc.crop == null ? 'Drag to choose the crop area.' : 'Crop ${doc.crop!.width} × ${doc.crop!.height} px', style: context.tt.bodySmall),
                    if (doc.crop != null) TextButton(onPressed: controller.removeCrop, child: const Text('Remove crop')),
                  ]),
                const SizedBox(height: 6),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(DfTokens.rMedium),
                    child: LayoutBuilder(builder: (context, box) {
                      controller.setViewport(box.maxWidth, box.maxHeight);
                      return Semantics(
                        label: 'Annotation canvas with ${doc.items.length} marks',
                        child: GestureDetector(
                          onPanStart: (d) => controller.dragStart(d.localPosition),
                          onPanUpdate: (d) => controller.dragUpdate(d.localPosition),
                          onPanEnd: (_) => controller.dragEnd(),
                          onTapUp: t == AnnotTool.text ? (d) => controller.addText(context, d.localPosition) : null,
                          child: CustomPaint(
                            size: Size(box.maxWidth, box.maxHeight),
                            painter: _EditorPainter(controller, controller.rev.value, context.df.surfaceMuted),
                          ),
                        ),
                      );
                    }),
                  ),
                ),
                const SizedBox(height: 4),
                Row(children: [
                  Expanded(
                    child: Text('${doc.items.length} marks${doc.crop == null ? '' : ' · cropped'} · ${controller.image!.dimensions}${t == AnnotTool.text ? ' · tap to place text' : ''}',
                        style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                  ),
                  TextButton(onPressed: doc.isEmpty ? null : controller.clear, child: const Text('Clear')),
                ]),
              ]),
      );
    });
  }
}

class _EditorPainter extends CustomPainter {
  _EditorPainter(this.c, this.rev, this.bg);
  final AnnotateController c;
  final int rev;
  final Color bg;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    final g = c.gpu, d = c.doc;
    if (g == null || d == null) return;
    paintMarkup(canvas, g, d.items, c.transform, draft: c.draft, crop: d.crop);
  }

  @override
  bool shouldRepaint(_EditorPainter old) => old.rev != rev || old.bg != bg;
}
