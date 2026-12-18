import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../domain/ui_inspector/measure_math.dart';
import 'workspace_view.dart';

/// Interactive screenshot canvas: one finger uses the active tool, two fingers zoom/pan.
/// All tool state is stored in image pixel coordinates; the transform only affects drawing.
class WorkspaceCanvas extends StatelessWidget {
  const WorkspaceCanvas({super.key, required this.c});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final colors = context.df;
    return DfLocal<WorkspaceCanvasController>(
      create: () => WorkspaceCanvasController(c),
      didUpdate: (g) => g.c = c,
      builder: (g) => LayoutBuilder(builder: (context, box) {
        c.setViewport(box.maxWidth, box.maxHeight);
        return ClipRect(
          child: Semantics(
            label: 'Screenshot canvas. ${c.semanticSummary()}',
            child: GestureDetector(
              onScaleStart: g.scaleStart,
              onScaleUpdate: g.scaleUpdate,
              onScaleEnd: g.scaleEnd,
              child: CustomPaint(
                size: Size(box.maxWidth, box.maxHeight),
                painter: _WorkspacePainter(c, colors.surfaceMuted, colors.border),
              ),
            ),
          ),
        );
      }),
    );
  }
}

enum _Drag { none, anchorA, anchorB, newRuler, picker, guideV, guideH, magnifier, reference, pan }

/// Gesture bookkeeping for one [WorkspaceCanvas]: what the current one-finger drag moves, and the
/// last focal point and scale of a two-finger zoom/pan. Tool state itself lives in [WorkspaceController].
class WorkspaceCanvasController extends GetxController {
  WorkspaceCanvasController(this.c);

  WorkspaceController c;

  _Drag _drag = _Drag.none;
  int _guideIndex = -1;
  double _lastScale = 1;
  Offset _lastFocal = Offset.zero;
  Pt? _refGrab;

  void scaleStart(ScaleStartDetails d) {
    _lastScale = 1;
    _lastFocal = d.localFocalPoint;
    if (d.pointerCount >= 2) {
      _drag = _Drag.pan;
      return;
    }
    final v = Pt(d.localFocalPoint.dx, d.localFocalPoint.dy);
    final p = c.transform.toImage(v);
    const hit = 28.0;
    switch (c.tool.value) {
      case WsTool.ruler:
        final a = c.anchorA, b = c.anchorB;
        if (a != null && c.transform.toView(a).distanceTo(v) < hit) {
          _drag = _Drag.anchorA;
        } else if (b != null && c.transform.toView(b).distanceTo(v) < hit) {
          _drag = _Drag.anchorB;
        } else {
          _drag = _Drag.newRuler;
          final s = c.snapPoint(p);
          c.anchorA = s;
          c.anchorB = s;
        }
      case WsTool.picker:
        _drag = _Drag.picker;
        c.setSample(p);
      case WsTool.magnifier:
        _drag = _Drag.magnifier;
        c.setLens(p);
      case WsTool.grid:
        _drag = _Drag.pan;
        for (var i = 0; i < c.guidesV.length; i++) {
          if ((c.transform.toView(Pt(c.guidesV[i], 0)).x - v.x).abs() < hit / 2) {
            _drag = _Drag.guideV;
            _guideIndex = i;
          }
        }
        for (var i = 0; i < c.guidesH.length; i++) {
          if ((c.transform.toView(Pt(0, c.guidesH[i])).y - v.y).abs() < hit / 2) {
            _drag = _Drag.guideH;
            _guideIndex = i;
          }
        }
      case WsTool.reference:
        if (c.refImage.value != null) {
          _drag = _Drag.reference;
          _refGrab = p - c.refOffset;
        } else {
          _drag = _Drag.pan;
        }
    }
    c.changed();
  }

  void scaleUpdate(ScaleUpdateDetails d) {
    if (d.pointerCount >= 2 || _drag == _Drag.pan) {
      final f = d.localFocalPoint;
      c.transform.panBy(Pt(f.dx - _lastFocal.dx, f.dy - _lastFocal.dy));
      if (d.pointerCount >= 2) {
        final factor = d.scale / _lastScale;
        c.transform.zoomAt(Pt(f.dx, f.dy), factor, minScale: c.minScale);
        _lastScale = d.scale;
        if (_drag != _Drag.pan) _drag = _Drag.pan; // a second finger turns any drag into zoom
      }
      _lastFocal = f;
      c.changed();
      return;
    }
    final p = c.transform.toImage(Pt(d.localFocalPoint.dx, d.localFocalPoint.dy));
    switch (_drag) {
      case _Drag.anchorA:
        c.anchorA = c.snapPoint(p);
      case _Drag.anchorB:
      case _Drag.newRuler:
        c.anchorB = c.snapPoint(p);
      case _Drag.picker:
        c.setSample(p);
      case _Drag.magnifier:
        c.setLens(p);
      case _Drag.guideV:
        if (_guideIndex < c.guidesV.length) c.guidesV[_guideIndex] = c.snapGuide(p.x, vertical: true);
      case _Drag.guideH:
        if (_guideIndex < c.guidesH.length) c.guidesH[_guideIndex] = c.snapGuide(p.y, vertical: false);
      case _Drag.reference:
        c.refOffset = p - (_refGrab ?? const Pt(0, 0));
      case _Drag.pan:
      case _Drag.none:
        break;
    }
    _lastFocal = d.localFocalPoint;
    c.changed();
  }

  void scaleEnd(ScaleEndDetails d) {
    if (_drag == _Drag.picker) c.commitSample();
    _drag = _Drag.none;
    _guideIndex = -1;
    c.changed();
  }
}

class _WorkspacePainter extends CustomPainter {
  _WorkspacePainter(this.c, this.bg, this.frame) : super(repaint: c.tick);
  final WorkspaceController c;
  final Color bg;
  final Color frame;

  static const Color accent = Colors.pinkAccent; // high-visibility measurement colour on any screenshot
  static const Color accentDark = Colors.black;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    final img = c.uiImage;
    final src = c.image;
    if (img == null || src == null) return;
    final t = c.transform;
    Offset v(Pt p) {
      final q = t.toView(p);
      return Offset(q.x, q.y);
    }

    final imgRect = Rect.fromPoints(v(const Pt(0, 0)), v(Pt(src.width.toDouble(), src.height.toDouble())));
    canvas.drawImageRect(img, Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()), imgRect,
        Paint()..filterQuality = t.scale >= 1 ? FilterQuality.none : FilterQuality.medium);
    canvas.drawRect(imgRect, Paint()
      ..style = PaintingStyle.stroke
      ..color = frame);

    // Reference overlay (UI-07)
    final ref = c.refUi;
    final refImg = c.refImage.value;
    if (ref != null && refImg != null) {
      final o = c.refOffset;
      final r = Rect.fromPoints(v(o), v(Pt(o.x + refImg.width * c.refScale, o.y + refImg.height * c.refScale)));
      canvas.drawImageRect(ref, Rect.fromLTWH(0, 0, refImg.width.toDouble(), refImg.height.toDouble()), r,
          Paint()
            ..filterQuality = FilterQuality.medium
            ..color = Color.fromRGBO(0, 0, 0, c.refOpacity.clamp(0, 1)));
      if (c.tool.value == WsTool.reference) {
        canvas.drawRect(r, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = accent);
      }
    }

    // Grid (UI-04)
    if (c.gridShown) _paintGrid(canvas, imgRect, v);

    switch (c.tool.value) {
      case WsTool.ruler:
        _paintRuler(canvas, v);
      case WsTool.picker:
        _paintPicker(canvas, v);
      case WsTool.magnifier:
        _paintMagnifier(canvas, size, img, v);
      case WsTool.grid:
      case WsTool.reference:
        break;
    }
  }

  void _paintGrid(Canvas canvas, Rect imgRect, Offset Function(Pt) v) {
    final p = c.prefs;
    final color = Color(p.gridColor.value).withValues(alpha: p.gridOpacity.value.clamp(0.05, 1));
    final line = Paint()
      ..color = color
      ..strokeWidth = 1;
    final spec = c.gridSpec;
    final w = c.image!.width.toDouble(), h = c.image!.height.toDouble();
    final xs = spec.verticalLines(w), ys = spec.horizontalLines(h);
    final stepView = xs.isEmpty ? double.infinity : (v(Pt(xs.first, 0)).dx - imgRect.left);
    if (stepView >= 3) {
      for (final x in xs) {
        final dx = v(Pt(x, 0)).dx;
        canvas.drawLine(Offset(dx, imgRect.top), Offset(dx, imgRect.bottom), line);
      }
      for (final y in ys) {
        final dy = v(Pt(0, y)).dy;
        canvas.drawLine(Offset(imgRect.left, dy), Offset(imgRect.right, dy), line);
      }
    }
    if (p.gridCenterLines.value) {
      final centre = Paint()
        ..color = color.withValues(alpha: math.min(1, color.a + 0.3))
        ..strokeWidth = 2;
      final cx = v(Pt(w / 2, 0)).dx, cy = v(Pt(0, h / 2)).dy;
      canvas.drawLine(Offset(cx, imgRect.top), Offset(cx, imgRect.bottom), centre);
      canvas.drawLine(Offset(imgRect.left, cy), Offset(imgRect.right, cy), centre);
    }
    final guide = Paint()
      ..color = Colors.cyan
      ..strokeWidth = 2;
    for (final x in c.guidesV) {
      final dx = v(Pt(x, 0)).dx;
      canvas.drawLine(Offset(dx, imgRect.top), Offset(dx, imgRect.bottom), guide);
      _label(canvas, '${Measurement.fmt(x)} px', Offset(dx + 4, imgRect.top + 4));
    }
    for (final y in c.guidesH) {
      final dy = v(Pt(0, y)).dy;
      canvas.drawLine(Offset(imgRect.left, dy), Offset(imgRect.right, dy), guide);
      _label(canvas, '${Measurement.fmt(y)} px', Offset(imgRect.left + 4, dy + 4));
    }
  }

  void _paintRuler(Canvas canvas, Offset Function(Pt) v) {
    final a = c.anchorA, b = c.anchorB;
    if (a == null || b == null) return;
    final pa = v(a), pb = v(b);
    final stroke = Paint()
      ..color = accent
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final m = Measurement(a, b);
    if (c.rectMode) {
      final r = Rect.fromPoints(pa, pb);
      canvas.drawRect(r, Paint()..color = accent.withValues(alpha: 0.12));
      canvas.drawRect(r, stroke);
      _label(canvas, '${Measurement.fmt(m.width)} × ${Measurement.fmt(m.height)} px', Offset(r.left, r.top - 24));
    } else {
      canvas.drawLine(pa, pb, stroke);
      final dash = Paint()
        ..color = accent.withValues(alpha: 0.6)
        ..strokeWidth = 1;
      canvas.drawLine(pa, Offset(pb.dx, pa.dy), dash);
      canvas.drawLine(Offset(pb.dx, pa.dy), pb, dash);
      _label(canvas, '${Measurement.fmt(m.diagonal)} px', Offset((pa.dx + pb.dx) / 2 + 6, (pa.dy + pb.dy) / 2 - 20));
    }
    for (final p in [pa, pb]) {
      canvas.drawCircle(p, 9, Paint()..color = Colors.white);
      canvas.drawCircle(p, 6, Paint()..color = accent);
    }
  }

  void _paintPicker(Canvas canvas, Offset Function(Pt) v) {
    final s = c.samplePixel;
    if (s == null) return;
    final tl = v(Pt(s.$1.toDouble(), s.$2.toDouble()));
    final br = v(Pt(s.$1 + 1.0, s.$2 + 1.0));
    final r = Rect.fromPoints(tl, br).inflate(1);
    final centre = r.center;
    final gap = math.max(6.0, r.width / 2 + 4);
    for (final color in [accentDark, Colors.white]) {
      final w = color == accentDark ? 4.0 : 2.0;
      final p = Paint()
        ..color = color
        ..strokeWidth = w;
      canvas.drawLine(centre.translate(-gap - 16, 0), centre.translate(-gap, 0), p);
      canvas.drawLine(centre.translate(gap, 0), centre.translate(gap + 16, 0), p);
      canvas.drawLine(centre.translate(0, -gap - 16), centre.translate(0, -gap), p);
      canvas.drawLine(centre.translate(0, gap), centre.translate(0, gap + 16), p);
    }
    if (r.width >= 4) {
      canvas.drawRect(r, Paint()
        ..style = PaintingStyle.stroke
        ..color = accent
        ..strokeWidth = 1.5);
    }
  }

  void _paintMagnifier(Canvas canvas, Size size, ui.Image img, Offset Function(Pt) v) {
    final src = c.lensSource;
    if (src == null) return;
    final zoom = c.prefs.magnification.value.clamp(2, 8);
    const d = 150.0;
    final sv = v(src);
    // Place the lens beside the source so it never covers the inspected area.
    var cx = sv.dx + d * 0.75;
    var cy = sv.dy - d * 0.75;
    if (cx + d / 2 > size.width) cx = sv.dx - d * 0.75;
    if (cy - d / 2 < 0) cy = sv.dy + d * 0.75;
    final lens = Rect.fromCenter(center: Offset(cx, cy), width: d, height: d);
    final srcSize = d / (c.transform.scale * zoom); // image px visible in the lens
    final srcRect = Rect.fromCenter(center: Offset(src.x, src.y), width: srcSize, height: srcSize);
    canvas.drawRect(Rect.fromPoints(v(Pt(srcRect.left, srcRect.top)), v(Pt(srcRect.right, srcRect.bottom))), Paint()
      ..style = PaintingStyle.stroke
      ..color = accent
      ..strokeWidth = 1.5);
    canvas.save();
    canvas.clipPath(Path()..addOval(lens));
    canvas.drawRect(lens, Paint()..color = bg);
    canvas.drawImageRect(img, srcRect, lens, Paint()..filterQuality = FilterQuality.none);
    canvas.restore();
    canvas.drawOval(lens, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..color = Colors.white);
    canvas.drawOval(lens.inflate(2), Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = accentDark);
    _label(canvas, '$zoom×', Offset(lens.center.dx - 12, lens.bottom - 26));
  }

  void _label(Canvas canvas, String text, Offset at) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
      textDirection: TextDirection.ltr,
    )..layout();
    final r = Rect.fromLTWH(at.dx, math.max(0, at.dy), tp.width + 10, tp.height + 6);
    canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(DfTokens.s4)), Paint()..color = accent);
    tp.paint(canvas, r.topLeft + const Offset(5, 3));
  }

  @override
  bool shouldRepaint(_WorkspacePainter old) => old.bg != bg || old.c != c;
}
