import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/ui_inspector/ui_store.dart';
import '../../../domain/ui_inspector/color_math.dart';
import '../../../domain/ui_inspector/image_codec.dart';
import '../../../domain/ui_inspector/measure_math.dart';
import 'common.dart';
import 'workspace_canvas.dart';

enum WsTool {
  ruler('Ruler', 'ui.ruler', Icons.straighten_rounded),
  picker('Color picker', 'ui.picker', Icons.colorize_rounded),
  grid('Grid', 'ui.grid', Icons.grid_on_rounded),
  magnifier('Magnifier', 'ui.magnifier', Icons.zoom_in_rounded),
  reference('Reference', 'ui.reference', Icons.layers_rounded);

  const WsTool(this.label, this.toolId, this.icon);
  final String label;
  final String toolId;
  final IconData icon;

  static WsTool parse(Object? arg) {
    final s = arg is Map ? arg['tool'] : arg;
    return WsTool.values.firstWhereOrNull((t) => t.name == s) ?? WsTool.ruler;
  }
}

/// UI-S03 Image inspection workspace (both platforms). Every measurement is in image pixels.
class WorkspaceController extends GetxController {
  final tool = WsTool.ruler.obs;
  final loading = false.obs;
  final ready = false.obs;
  final error = RxnString();
  final rev = 0.obs; // panel rebuilds
  final tick = ValueNotifier<int>(0); // canvas repaints
  bool returnColor = false;

  RgbaImage? image;
  ui.Image? uiImage;
  final transform = ViewTransform();
  double _viewW = 0, _viewH = 0;
  bool _needsFit = false;

  // Ruler
  Pt? anchorA;
  Pt? anchorB;
  // Picker
  Pt? sample;
  Rgb? sampled;
  // Grid guides (per screenshot, in memory)
  final guidesV = <double>[];
  final guidesH = <double>[];
  // Magnifier
  Pt? lensSource;
  // Reference
  final refImage = Rxn<RgbaImage>();
  ui.Image? refUi;
  Pt refOffset = const Pt(0, 0);
  double refScale = 1;

  UiPrefs get prefs => UiInspectorStore.to.prefs;

  @override
  void onInit() {
    super.onInit();
    tool.value = WsTool.parse(Get.arguments);
    returnColor = Get.arguments is Map && (Get.arguments as Map)['returnColor'] == true;
    _init();
  }

  Future<void> _init() async {
    try {
      await UiInspectorStore.to.ensureReady();
      ready.value = true;
    } catch (e) {
      Logger.logs('Workspace prefs: $e');
      error.value = 'Inspector preferences could not be opened.';
    }
  }

  @override
  void onClose() {
    uiImage?.dispose();
    refUi?.dispose();
    tick.dispose();
    super.onClose();
  }

  void changed() {
    tick.value++;
    rev.value++;
  }

  double get minScale {
    final im = image;
    if (im == null || _viewW <= 0) return 0.01;
    return math.min(_viewW / im.width, _viewH / im.height) * 0.5;
  }

  void setViewport(double w, double h) {
    final changedSize = (w - _viewW).abs() > 0.5 || (h - _viewH).abs() > 0.5;
    _viewW = w;
    _viewH = h;
    if ((_needsFit || changedSize) && image != null && w > 0 && h > 0) {
      if (_needsFit) {
        transform.fit(image!.width.toDouble(), image!.height.toDouble(), w, h);
        _needsFit = false;
      }
    }
  }

  void selectTool(WsTool t) {
    tool.value = t;
    changed();
  }

  Future<void> openImage() async {
    try {
      final picked = await ImageInput.pick();
      if (picked == null) return;
      loading.value = true;
      error.value = null;
      final decoded = await ImageCodec.decode(picked.bytes, name: picked.name);
      final gpu = await ImageInput.toUiImage(decoded.width, decoded.height, decoded.rgba);
      setImage(decoded, gpu);
    } catch (e) {
      Logger.logs('openImage: $e');
      error.value = ImageInput.errorText(e);
    } finally {
      loading.value = false;
    }
  }

  /// Installs a decoded image (also used by tests) and resets per-image tool state.
  void setImage(RgbaImage decoded, ui.Image gpu) {
    uiImage?.dispose();
    image = decoded;
    uiImage = gpu;
    anchorA = null;
    anchorB = null;
    sample = null;
    sampled = null;
    guidesV.clear();
    guidesH.clear();
    lensSource = Pt(decoded.width / 2, decoded.height / 2);
    _needsFit = true;
    if (_viewW > 0) {
      transform.fit(decoded.width.toDouble(), decoded.height.toDouble(), _viewW, _viewH);
      _needsFit = false;
    }
    changed();
  }

  // ── View ────────────────────────────────────────────────────
  void zoomBy(double f) {
    transform.zoomAt(Pt(_viewW / 2, _viewH / 2), f, minScale: minScale);
    changed();
  }

  void fit() {
    final im = image;
    if (im == null) return;
    transform.fit(im.width.toDouble(), im.height.toDouble(), _viewW, _viewH);
    changed();
  }

  void actualPixels() {
    transform.zoomAt(Pt(_viewW / 2, _viewH / 2), 1 / transform.scale, minScale: minScale);
    changed();
  }

  // ── Ruler ───────────────────────────────────────────────────
  bool get rectMode => ready.value ? prefs.rulerRect.value : true;

  Pt snapPoint(Pt p) {
    final im = image!;
    var s = PixelGrid.snapToEdge(p, im.width, im.height);
    if (ready.value && prefs.gridSnap.value && gridShown) {
      s = Pt(gridSpec.snap(s.x, im.width.toDouble(), vertical: true, tolerance: 8 / transform.scale),
          gridSpec.snap(s.y, im.height.toDouble(), vertical: false, tolerance: 8 / transform.scale));
      for (final g in guidesV) {
        if ((g - s.x).abs() * transform.scale < 8) s = Pt(g, s.y);
      }
      for (final g in guidesH) {
        if ((g - s.y).abs() * transform.scale < 8) s = Pt(s.x, g);
      }
    }
    return s;
  }

  Measurement? get measurement => anchorA == null || anchorB == null ? null : Measurement(anchorA!, anchorB!);

  UserScale? get userScale {
    if (!ready.value) return null;
    final s = UserScale(prefs.rulerScale.value, unit: prefs.rulerUnit.value);
    return s.valid ? s : null;
  }

  void clearRuler() {
    anchorA = null;
    anchorB = null;
    changed();
  }

  /// Moves anchor B by whole pixels (keyboard/one-hand precision).
  void nudge(int dx, int dy) {
    final im = image;
    if (im == null) return;
    switch (tool.value) {
      case WsTool.ruler:
        if (anchorB != null) anchorB = PixelGrid.snapToEdge(anchorB! + Pt(dx.toDouble(), dy.toDouble()), im.width, im.height);
      case WsTool.picker:
        final s = samplePixel ?? (im.width ~/ 2, im.height ~/ 2);
        setSample(Pt(s.$1 + dx + 0.5, s.$2 + dy + 0.5));
        commitSample();
      case WsTool.magnifier:
        final l = lensSource ?? Pt(im.width / 2, im.height / 2);
        setLens(l + Pt(dx.toDouble(), dy.toDouble()));
      case WsTool.reference:
        refOffset = refOffset + Pt(dx.toDouble(), dy.toDouble());
      case WsTool.grid:
        break;
    }
    changed();
  }

  // ── Picker ──────────────────────────────────────────────────
  (int, int)? get samplePixel {
    final im = image;
    if (im == null || sample == null) return null;
    return PixelGrid.pixelAt(sample!, im.width, im.height);
  }

  void setSample(Pt p) {
    final im = image!;
    sample = Pt(p.x.clamp(0, im.width - 0.001).toDouble(), p.y.clamp(0, im.height - 0.001).toDouble());
    final px = samplePixel;
    sampled = px == null ? null : Rgb.fromArgb(im.argbAt(px.$1, px.$2));
  }

  /// Stores the sampled colour as the last colour + history (deduplicated).
  Future<void> commitSample() async {
    final c = sampled;
    if (c == null) return;
    try {
      await UiInspectorStore.to.addColor(c.opaque, source: 'screenshot');
    } catch (e) {
      Logger.logs('commitSample: $e');
    }
  }

  // ── Grid ────────────────────────────────────────────────────
  bool get gridShown => ready.value && (tool.value == WsTool.grid || prefs.gridVisible.value);

  GridSpec get gridSpec => GridSpec(
        mode: prefs.gridMode.value == 'rowsColumns' ? GridMode.rowsColumns : GridMode.spacing,
        spacingPx: prefs.gridSpacing.value,
        rows: prefs.gridRows.value,
        columns: prefs.gridColumns.value,
      );

  double snapGuide(double v, {required bool vertical}) {
    final im = image!;
    final extent = (vertical ? im.width : im.height).toDouble();
    var s = v.round().clamp(0, extent).toDouble();
    if (prefs.gridSnap.value) s = gridSpec.snap(s, extent, vertical: vertical, tolerance: 8 / transform.scale);
    return s;
  }

  void addGuide({required bool vertical}) {
    final im = image;
    if (im == null) return;
    (vertical ? guidesV : guidesH).add(((vertical ? im.width : im.height) / 2).roundToDouble());
    changed();
  }

  void clearGuides() {
    guidesV.clear();
    guidesH.clear();
    changed();
  }

  Future<void> savePref<T>(Future<void> Function() save) async {
    try {
      await save();
    } catch (e) {
      Logger.logs('save pref: $e');
    }
    changed();
  }

  Future<void> resetGrid() async {
    await savePref(() async {
      await prefs.gridMode.delete();
      await prefs.gridSpacing.delete();
      await prefs.gridRows.delete();
      await prefs.gridColumns.delete();
      await prefs.gridOpacity.delete();
      await prefs.gridColor.delete();
      await prefs.gridCenterLines.delete();
      await prefs.gridSnap.delete();
    });
  }

  // ── Magnifier ───────────────────────────────────────────────
  void setLens(Pt p) {
    final im = image!;
    lensSource = Pt(p.x.clamp(0, im.width).toDouble(), p.y.clamp(0, im.height).toDouble());
  }

  // ── Reference ───────────────────────────────────────────────
  double get refOpacity => ready.value ? prefs.referenceOpacity.value : 0.5;

  Future<void> openReference() async {
    try {
      final picked = await ImageInput.pick();
      if (picked == null) return;
      loading.value = true;
      final decoded = await ImageCodec.decode(picked.bytes, name: picked.name);
      final gpu = await ImageInput.toUiImage(decoded.width, decoded.height, decoded.rgba);
      refUi?.dispose();
      refUi = gpu;
      refImage.value = decoded;
      fitReference();
    } catch (e) {
      Logger.logs('openReference: $e');
      DfFeedback.toast(ImageInput.errorText(e), error: true);
    } finally {
      loading.value = false;
    }
  }

  /// Scales the reference to the screenshot width, top-left aligned.
  void fitReference() {
    final r = refImage.value, im = image;
    if (r == null || im == null) return;
    refOffset = const Pt(0, 0);
    refScale = im.width / r.width;
    changed();
  }

  Future<void> resetReference() async {
    refOffset = const Pt(0, 0);
    refScale = 1;
    await savePref(prefs.referenceOpacity.delete);
  }

  String semanticSummary() {
    final im = image;
    if (im == null) return 'No image open.';
    final m = measurement;
    return switch (tool.value) {
      WsTool.ruler => m == null ? 'Drag to measure.' : m.summary(rectangle: rectMode),
      WsTool.picker => sampled == null ? 'Drag to sample a pixel.' : 'Sampled ${sampled!.hex}',
      _ => '${im.dimensions}, zoom ${(transform.scale * 100).round()}%',
    };
  }
}

class WorkspaceBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(WorkspaceController.new);
}

class WorkspaceView extends GetView<WorkspaceController> {
  const WorkspaceView({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final t = controller.tool.value;
      controller.rev.value; // panel follows canvas changes
      final hasImage = controller.image != null;
      return DfPage(
        title: hasImage ? controller.image!.name : 'Image workspace',
        toolId: t.toolId,
        scrollable: false,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        actions: [
          if (hasImage) IconButton(tooltip: 'Open another screenshot', icon: const Icon(Icons.image_search_rounded), onPressed: controller.openImage),
          if (hasImage && controller.ready.value)
            IconButton(
              tooltip: controller.prefs.gridVisible.value ? 'Hide grid' : 'Show grid',
              icon: Icon(controller.prefs.gridVisible.value ? Icons.grid_on_rounded : Icons.grid_off_rounded),
              onPressed: () => controller.savePref(() => controller.prefs.gridVisible.save(!controller.prefs.gridVisible.value)),
            ),
        ],
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DfChoiceChips<WsTool>(values: WsTool.values, selected: t, label: (x) => x.label, onSelected: controller.selectTool),
            const SizedBox(height: 8),
            if (!hasImage)
              Expanded(child: SingleChildScrollView(child: _EmptyWorkspace(c: controller)))
            else ...[
              Expanded(
                flex: 5,
                child: Stack(children: [
                  Positioned.fill(
                    child: ClipRRect(borderRadius: BorderRadius.circular(DfTokens.rMedium), child: WorkspaceCanvas(c: controller)),
                  ),
                  Positioned(right: 4, top: 4, child: _ZoomBar(c: controller)),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  '${controller.image!.dimensions} · ${controller.image!.format} · zoom ${(controller.transform.scale * 100).round()}% · two fingers to zoom/pan',
                  style: context.tt.bodySmall?.copyWith(color: context.df.textMuted),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Expanded(flex: 4, child: SingleChildScrollView(child: _ToolPanel(c: controller))),
            ],
          ],
        ),
      );
    });
  }
}

class _EmptyWorkspace extends StatelessWidget {
  const _EmptyWorkspace({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    return Obx(() => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (c.error.value != null) DfBanner(c.error.value!, tone: DfTone.error, title: 'Could not open the image'),
            if (c.loading.value)
              const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
            else
              DfEmptyState(
                icon: Icons.image_outlined,
                title: 'Open a screenshot',
                message: 'Choose a PNG or JPEG. Measurements use the image\'s own pixels; zooming never changes them. The original file is not modified.',
                action: 'Open screenshot',
                onAction: c.openImage,
              ),
            if (GetPlatform.isIOS)
              const DfBanner('System-wide floating tools are not available on iOS. All screenshot-based inspection tools work here.', tone: DfTone.info),
          ],
        ));
  }
}

class _ZoomBar extends StatelessWidget {
  const _ZoomBar({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    Widget b(String tip, IconData i, VoidCallback f) => IconButton.filledTonal(tooltip: tip, icon: Icon(i, size: 20), onPressed: f);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      b('Zoom in', Icons.add_rounded, () => c.zoomBy(1.5)),
      b('Zoom out', Icons.remove_rounded, () => c.zoomBy(1 / 1.5)),
      b('Fit to view', Icons.fit_screen_rounded, c.fit),
      b('Actual pixels (100%)', Icons.crop_free_rounded, c.actualPixels),
    ]);
  }
}

class _Nudge extends StatelessWidget {
  const _Nudge({required this.c, required this.what});
  final WorkspaceController c;
  final String what;

  @override
  Widget build(BuildContext context) {
    Widget b(String dir, IconData i, int dx, int dy) => IconButton(tooltip: 'Move $what 1 px $dir', icon: Icon(i), onPressed: () => c.nudge(dx, dy));
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
      Text('Nudge $what', style: context.tt.bodySmall),
      b('left', Icons.keyboard_arrow_left_rounded, -1, 0),
      b('up', Icons.keyboard_arrow_up_rounded, 0, -1),
      b('down', Icons.keyboard_arrow_down_rounded, 0, 1),
      b('right', Icons.keyboard_arrow_right_rounded, 1, 0),
    ]);
  }
}

class _ToolPanel extends StatelessWidget {
  const _ToolPanel({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    if (!c.ready.value) return const SizedBox.shrink();
    return switch (c.tool.value) {
      WsTool.ruler => _RulerPanel(c: c),
      WsTool.picker => _PickerPanel(c: c),
      WsTool.grid => _GridPanel(c: c),
      WsTool.magnifier => _MagnifierPanel(c: c),
      WsTool.reference => _ReferencePanel(c: c),
    };
  }
}

class _RulerPanel extends StatelessWidget {
  const _RulerPanel({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final m = c.measurement;
    final scale = c.userScale;
    String est(double px) => scale == null ? '' : '≈ ${Measurement.fmt(scale.toUnits(px))} ${scale.unit}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SegmentedButton<bool>(
          segments: const [ButtonSegment(value: true, label: Text('Rectangle')), ButtonSegment(value: false, label: Text('Two points'))],
          selected: {c.rectMode},
          onSelectionChanged: (s) => c.savePref(() => c.prefs.rulerRect.save(s.first)),
        ),
        const InspectorChip('Image pixels', tone: DfTone.info),
      ]),
      const SizedBox(height: 8),
      if (m == null)
        Text('Drag on the screenshot to measure. Drag a handle to adjust it.', style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted))
      else ...[
        LayoutBuilder(builder: (context, box) {
          final w = (box.maxWidth - 8) / 2;
          final tiles = c.rectMode
              ? [('Width', m.width), ('Height', m.height), ('Diagonal', m.diagonal), ('Left, top', -1.0)]
              : [('Δx', m.dx), ('Δy', m.dy), ('Distance', m.diagonal), ('Left, top', -1.0)];
          return Wrap(spacing: 8, runSpacing: 8, children: [
            for (final t in tiles)
              SizedBox(
                width: w,
                child: t.$2 < 0
                    ? DfStatTile(label: 'Origin', value: '${Measurement.fmt(m.left)}, ${Measurement.fmt(m.top)}', unit: 'px')
                    : DfStatTile(label: t.$1, value: Measurement.fmt(t.$2), unit: 'px', caption: scale == null ? null : '${est(t.$2)} (estimated)'),
              ),
          ]);
        }),
        const SizedBox(height: 8),
        _Nudge(c: c, what: 'end handle'),
        DfOutputActions(
          onCopy: () => DfFeedback.copy(m.summary(rectangle: c.rectMode, scale: scale), what: 'Measurement'),
          onReset: c.clearRuler,
        ),
      ],
      const SizedBox(height: 8),
      DfAdvancedSection(
        title: 'Estimated scale',
        summary: scale == null ? 'Off: results in image pixels only' : '${Measurement.fmt(scale.pxPerUnit)} px per ${scale.unit} (estimated)',
        children: [
          Text(
            'A screenshot does not record its density, so DevFriend cannot know dp/pt sizes. If you know the scale (for example 2.625 px per dp), enter it; results are labelled estimated. '
            'This is not the source code\'s layout size.',
            style: context.tt.bodySmall?.copyWith(color: context.df.textMuted),
          ),
          const SizedBox(height: 8),
          _ScaleField(c: c),
        ],
      ),
    ]);
  }
}

class _ScaleField extends StatelessWidget {
  const _ScaleField({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    return DfLocal<_ScaleFieldController>(
      create: () => _ScaleFieldController(c.prefs.rulerScale.value > 0 ? Measurement.fmt(c.prefs.rulerScale.value) : ''),
      builder: (f) => Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SizedBox(
          width: 160,
          child: TextField(
            controller: f.text,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'px per ${c.prefs.rulerUnit.value}', errorText: f.error),
            onChanged: (v) {
              final d = double.tryParse(v.trim());
              if (v.trim().isEmpty) {
                f.setError(null);
                c.savePref(() => c.prefs.rulerScale.save(0));
              } else if (d == null || d <= 0 || d > 20) {
                f.setError('Enter 0.1-20');
              } else {
                f.setError(null);
                c.savePref(() => c.prefs.rulerScale.save(d));
              }
            },
          ),
        ),
        DfChoiceChips<String>(values: const ['dp', 'pt'], selected: c.prefs.rulerUnit.value, label: (s) => s, onSelected: (s) => c.savePref(() => c.prefs.rulerUnit.save(s))),
      ]),
    );
  }
}

/// Local state of [_ScaleField]: the typed scale and its validation error.
class _ScaleFieldController extends GetxController {
  _ScaleFieldController(this._initial);
  final String _initial;
  late final TextEditingController text;
  String? error;

  @override
  void onInit() {
    super.onInit();
    text = TextEditingController(text: _initial);
  }

  void setError(String? message) {
    error = message;
    update();
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}

class _PickerPanel extends StatelessWidget {
  const _PickerPanel({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final col = c.sampled;
    final px = c.samplePixel;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (col == null || px == null)
        Text('Drag on the screenshot to sample a pixel. The colour is saved to your history when you lift your finger.', style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted))
      else ...[
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Semantics(label: 'Magnified pixels around ${px.$1}, ${px.$2}', child: SizedBox(width: 110, height: 110, child: CustomPaint(painter: _LoupePainter(c.image!, px.$1, px.$2, context.df.border)))),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Pixel ${px.$1}, ${px.$2}', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
              SelectableText(c.image!.hasAlpha ? col.hexWithAlpha : col.hex, style: AppTheme.mono(context, size: 18).copyWith(fontWeight: FontWeight.w700)),
              Wrap(spacing: 6, runSpacing: 6, children: [
                CopyChip(label: 'HEX', value: col.hex),
                CopyChip(label: 'RGB', value: c.image!.hasAlpha ? col.rgbaString : col.rgbString),
                CopyChip(label: 'HSL', value: col.hsl.display),
              ]),
            ]),
          ),
        ]),
        _Nudge(c: c, what: 'sample'),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (c.returnColor) FilledButton.icon(onPressed: () => Get.back(result: col.hex), icon: const Icon(Icons.check_rounded), label: const Text('Use this colour')),
          OutlinedButton.icon(onPressed: () => saveColorToPalette(context, col.opaque), icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('Save to palette')),
          if (!c.returnColor)
            OutlinedButton.icon(onPressed: () => Get.toNamed(PageNames.uiContrast, arguments: {'foreground': col.hex}), icon: const Icon(Icons.contrast_rounded, size: 18), label: const Text('Check contrast')),
          TextButton(onPressed: () => Get.toNamed(PageNames.uiColors), child: const Text('Colour history')),
        ]),
        Text(
          'Values are the file\'s stored sRGB pixel. Screenshot scaling, compression (JPEG) and colour management can differ from the design token.',
          style: context.tt.bodySmall?.copyWith(color: context.df.textMuted),
        ),
      ],
    ]);
  }
}

/// Nearest-neighbour 11×11 preview read directly from the decoded pixels.
class _LoupePainter extends CustomPainter {
  _LoupePainter(this.img, this.x, this.y, this.border);
  final RgbaImage img;
  final int x;
  final int y;
  final Color border;
  static const n = 11;

  @override
  void paint(Canvas canvas, Size size) {
    final cell = size.width / n;
    final p = Paint();
    for (var j = 0; j < n; j++) {
      for (var i = 0; i < n; i++) {
        final px = x + i - n ~/ 2, py = y + j - n ~/ 2;
        if (px < 0 || py < 0 || px >= img.width || py >= img.height) {
          p.color = border;
        } else {
          p.color = Color(img.argbAt(px, py) | 0xFF000000);
        }
        canvas.drawRect(Rect.fromLTWH(i * cell, j * cell, cell + 0.5, cell + 0.5), p);
      }
    }
    final c = Rect.fromLTWH((n ~/ 2) * cell, (n ~/ 2) * cell, cell, cell);
    canvas.drawRect(c.inflate(1), Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..color = Colors.black);
    canvas.drawRect(c, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = Colors.white);
    canvas.drawRect(Offset.zero & size, Paint()
      ..style = PaintingStyle.stroke
      ..color = border);
  }

  @override
  bool shouldRepaint(_LoupePainter old) => old.x != x || old.y != y || old.img != img;
}

class _GridPanel extends StatelessWidget {
  const _GridPanel({required this.c});
  final WorkspaceController c;

  static const _colors = [(Colors.pinkAccent, 'Pink'), (Colors.cyan, 'Cyan'), (Colors.amber, 'Amber'), (Colors.black, 'Black'), (Colors.white, 'White')];

  @override
  Widget build(BuildContext context) {
    final p = c.prefs;
    final spacingMode = p.gridMode.value != 'rowsColumns';
    final spec = c.gridSpec;
    final tooDense = spacingMode && c.image != null && spec.spacingPx * c.transform.scale < 3;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DfChoiceChips<bool>(values: const [true, false], selected: spacingMode, label: (b) => b ? 'Spacing' : 'Rows & columns', onSelected: (b) => c.savePref(() => p.gridMode.save(b ? 'spacing' : 'rowsColumns'))),
      if (spacingMode)
        DfSliderField(label: 'Spacing', value: p.gridSpacing.value.clamp(2, 200).toDouble(), min: 2, max: 200, unit: 'px', onChanged: (v) => c.savePref(() => p.gridSpacing.save(v.roundToDouble())))
      else ...[
        DfSliderField(label: 'Columns', value: p.gridColumns.value.clamp(1, 24).toDouble(), min: 1, max: 24, divisions: 23, onChanged: (v) => c.savePref(() => p.gridColumns.save(v.round()))),
        DfSliderField(label: 'Rows', value: p.gridRows.value.clamp(1, 24).toDouble(), min: 1, max: 24, divisions: 23, onChanged: (v) => c.savePref(() => p.gridRows.save(v.round()))),
      ],
      if (tooDense) Text('Zoom in to see lines this dense.', style: context.tt.bodySmall?.copyWith(color: context.df.warning)),
      DfSliderField(label: 'Opacity', value: (p.gridOpacity.value * 100).clamp(5, 100).toDouble(), min: 5, max: 100, unit: '%', onChanged: (v) => c.savePref(() => p.gridOpacity.save(v / 100))),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final col in _colors)
          ChoiceChip(
            label: Text(col.$2),
            avatar: CircleAvatar(backgroundColor: col.$1, radius: 8),
            selected: p.gridColor.value == col.$1.toARGB32(),
            onSelected: (_) => c.savePref(() => p.gridColor.save(col.$1.toARGB32())),
          ),
      ]),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Centre lines'), value: p.gridCenterLines.value, onChanged: (v) => c.savePref(() => p.gridCenterLines.save(v))),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Snap guides and ruler to grid'), value: p.gridSnap.value, onChanged: (v) => c.savePref(() => p.gridSnap.save(v))),
      SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Keep grid visible in other tools'), value: p.gridVisible.value, onChanged: (v) => c.savePref(() => p.gridVisible.save(v))),
      Text('Guides: ${c.guidesV.length} vertical, ${c.guidesH.length} horizontal. Drag a guide on the canvas to move it.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
      const SizedBox(height: 6),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(onPressed: () => c.addGuide(vertical: true), icon: const Icon(Icons.vertical_align_center_rounded, size: 18), label: const Text('Vertical guide')),
        OutlinedButton.icon(onPressed: () => c.addGuide(vertical: false), icon: const Icon(Icons.horizontal_rule_rounded, size: 18), label: const Text('Horizontal guide')),
        if (c.guidesV.isNotEmpty || c.guidesH.isNotEmpty) TextButton(onPressed: c.clearGuides, child: const Text('Clear guides')),
        TextButton.icon(onPressed: c.resetGrid, icon: const Icon(Icons.restart_alt_rounded, size: 18), label: const Text('Reset grid')),
      ]),
    ]);
  }
}

class _MagnifierPanel extends StatelessWidget {
  const _MagnifierPanel({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final z = c.prefs.magnification.value.clamp(2, 8);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DfSliderField(label: 'Magnification', value: z.toDouble(), min: 2, max: 8, divisions: 6, unit: '×', onChanged: (v) => c.savePref(() => c.prefs.magnification.save(v.round()))),
      Text('Drag on the screenshot to move the inspected area; the lens stays beside it. Zoom is relative to the current view (${z}x of ${(c.transform.scale * 100).round()}%).',
          style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
      _Nudge(c: c, what: 'lens'),
    ]);
  }
}

class _ReferencePanel extends StatelessWidget {
  const _ReferencePanel({required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final r = c.refImage.value;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        FilledButton.tonalIcon(onPressed: c.openReference, icon: const Icon(Icons.image_search_rounded), label: Text(r == null ? 'Choose reference image' : 'Change reference')),
        if (r != null) Text('${r.name} · ${r.dimensions}', style: context.tt.bodySmall),
      ]),
      if (r == null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Overlay a design or an earlier screenshot to compare alignment. Both images stay unchanged.', style: context.tt.bodyMedium?.copyWith(color: context.df.textMuted)),
        )
      else ...[
        DfSliderField(label: 'Opacity', value: (c.refOpacity * 100).clamp(0, 100).toDouble(), min: 0, max: 100, unit: '%', onChanged: (v) => c.savePref(() => c.prefs.referenceOpacity.save(v / 100))),
        DfSliderField(label: 'Scale', value: (c.refScale * 100).clamp(10, 400).toDouble(), min: 10, max: 400, unit: '%', onChanged: (v) {
          c.refScale = v / 100;
          c.changed();
        }),
        Text('Position ${Measurement.fmt(c.refOffset.x)}, ${Measurement.fmt(c.refOffset.y)} px. Drag on the canvas to move the reference.', style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
        _Nudge(c: c, what: 'reference'),
        Wrap(spacing: 8, children: [
          OutlinedButton(onPressed: c.fitReference, child: const Text('Fit to width')),
          TextButton.icon(onPressed: c.resetReference, icon: const Icon(Icons.restart_alt_rounded, size: 18), label: const Text('Reset')),
        ]),
      ],
    ]);
  }
}
