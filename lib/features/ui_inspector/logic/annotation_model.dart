import 'dart:math' as math;

import 'measure_math.dart';

enum AnnotTool {
  arrow('Arrow'),
  rectangle('Rectangle'),
  circle('Circle'),
  text('Text'),
  highlighter('Highlighter'),
  redact('Redact'),
  blur('Blur'),
  crop('Crop');

  const AnnotTool(this.label);
  final String label;

  /// Tools defined by a drag from one corner to another.
  bool get isBox => this != AnnotTool.highlighter && this != AnnotTool.text;
}

/// One mark in image pixel coordinates (independent of zoom).
class Annotation {
  const Annotation({required this.tool, required this.points, this.color = 0xFFE5484D, this.stroke = 4, this.text});

  final AnnotTool tool;
  final List<Pt> points; // 2 points for box/arrow tools, a polyline for the highlighter, 1 for text
  final int color; // ARGB
  final double stroke; // image px
  final String? text;

  Pt get start => points.first;
  Pt get end => points.last;

  /// Normalised bounds (left, top, right, bottom) of a box-type annotation.
  (double, double, double, double) get bounds {
    var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
    for (final p in points) {
      l = math.min(l, p.x);
      t = math.min(t, p.y);
      r = math.max(r, p.x);
      b = math.max(b, p.y);
    }
    return (l, t, r, b);
  }
}

/// Integer crop rectangle in image pixels.
class CropRect {
  const CropRect(this.left, this.top, this.right, this.bottom);
  final int left;
  final int top;
  final int right;
  final int bottom;
  int get width => right - left;
  int get height => bottom - top;

  static CropRect? fromPoints(Pt a, Pt b, int imgW, int imgH) {
    final l = math.min(a.x, b.x).round().clamp(0, imgW);
    final r = math.max(a.x, b.x).round().clamp(0, imgW);
    final t = math.min(a.y, b.y).round().clamp(0, imgH);
    final bt = math.max(a.y, b.y).round().clamp(0, imgH);
    if (r - l < 2 || bt - t < 2) return null;
    return CropRect(l, t, r, bt);
  }

  @override
  bool operator ==(Object other) => other is CropRect && other.left == left && other.top == top && other.right == right && other.bottom == bottom;
  @override
  int get hashCode => Object.hash(left, top, right, bottom);
}

class _Snapshot {
  const _Snapshot(this.items, this.crop);
  final List<Annotation> items;
  final CropRect? crop;
}

/// Annotation document with snapshot-based undo/redo. The original image is never modified; marks and
/// the crop are applied only when a flattened copy is exported.
class AnnotationDoc {
  AnnotationDoc(this.imageWidth, this.imageHeight);

  final int imageWidth;
  final int imageHeight;
  static const maxHistory = 100;

  List<Annotation> _items = const [];
  CropRect? _crop;
  final _undo = <_Snapshot>[];
  final _redo = <_Snapshot>[];

  List<Annotation> get items => List.unmodifiable(_items);
  CropRect? get crop => _crop;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get isEmpty => _items.isEmpty && _crop == null;
  bool get hasBlur => _items.any((a) => a.tool == AnnotTool.blur);

  void _push() {
    _undo.add(_Snapshot(_items, _crop));
    if (_undo.length > maxHistory) _undo.removeAt(0);
    _redo.clear();
  }

  void add(Annotation a) {
    if (a.tool == AnnotTool.crop) {
      setCrop(CropRect.fromPoints(a.start, a.end, imageWidth, imageHeight));
      return;
    }
    _push();
    _items = [..._items, a];
  }

  void setCrop(CropRect? c) {
    if (c == _crop) return;
    _push();
    _crop = c;
  }

  void clear() {
    if (isEmpty) return;
    _push();
    _items = const [];
    _crop = null;
  }

  void undo() {
    if (!canUndo) return;
    _redo.add(_Snapshot(_items, _crop));
    final s = _undo.removeLast();
    _items = s.items;
    _crop = s.crop;
  }

  void redo() {
    if (!canRedo) return;
    _undo.add(_Snapshot(_items, _crop));
    final s = _redo.removeLast();
    _items = s.items;
    _crop = s.crop;
  }

  /// Output size of the flattened export.
  (int, int) get outputSize => _crop == null ? (imageWidth, imageHeight) : (_crop!.width, _crop!.height);
}
