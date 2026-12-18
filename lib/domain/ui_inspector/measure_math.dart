import 'dart:math' as math;

/// A point in image pixel space (or view space where stated). Pure Dart to keep the maths testable.
class Pt {
  const Pt(this.x, this.y);
  final double x;
  final double y;

  Pt operator +(Pt o) => Pt(x + o.x, y + o.y);
  Pt operator -(Pt o) => Pt(x - o.x, y - o.y);
  Pt scale(double f) => Pt(x * f, y * f);
  double distanceTo(Pt o) => math.sqrt(math.pow(x - o.x, 2) + math.pow(y - o.y, 2));

  @override
  bool operator ==(Object other) => other is Pt && other.x == x && other.y == y;
  @override
  int get hashCode => Object.hash(x, y);
  @override
  String toString() => 'Pt($x, $y)';
}

/// Maps between view coordinates (logical px on screen) and image pixel coordinates.
/// `view = image * scale + offset`. Zooming or panning changes only [scale]/[offset]; every measurement
/// is taken in image space, so the measured distance never depends on the zoom level.
class ViewTransform {
  ViewTransform({this.scale = 1, this.offset = const Pt(0, 0)});

  double scale;
  Pt offset;

  static const minZoomFactor = 0.05;
  static const maxScale = 64.0;

  Pt toImage(Pt view) => Pt((view.x - offset.x) / scale, (view.y - offset.y) / scale);
  Pt toView(Pt image) => Pt(image.x * scale + offset.x, image.y * scale + offset.y);

  /// Fits an image of [imgW]x[imgH] centred into a [viewW]x[viewH] viewport.
  void fit(double imgW, double imgH, double viewW, double viewH) {
    if (imgW <= 0 || imgH <= 0 || viewW <= 0 || viewH <= 0) return;
    scale = math.min(viewW / imgW, viewH / imgH);
    offset = Pt((viewW - imgW * scale) / 2, (viewH - imgH * scale) / 2);
  }

  /// Zooms by [factor] keeping the image point under [focalView] fixed on screen.
  void zoomAt(Pt focalView, double factor, {double minScale = 0.01}) {
    final anchor = toImage(focalView);
    scale = (scale * factor).clamp(minScale, maxScale).toDouble();
    offset = Pt(focalView.x - anchor.x * scale, focalView.y - anchor.y * scale);
  }

  void panBy(Pt deltaView) => offset = offset + deltaView;

  ViewTransform copy() => ViewTransform(scale: scale, offset: offset);
}

/// Pixel-grid helpers. Ruler anchors sit on pixel *edges* (integer coordinates), so a rectangle from
/// (10,10) to (20,30) covers exactly 10x20 pixels.
class PixelGrid {
  PixelGrid._();

  static Pt snapToEdge(Pt p, int width, int height) =>
      Pt(p.x.round().clamp(0, width).toDouble(), p.y.round().clamp(0, height).toDouble());

  /// The pixel containing [p] (for colour sampling), or null outside the image.
  static (int, int)? pixelAt(Pt p, int width, int height) {
    final x = p.x.floor(), y = p.y.floor();
    if (x < 0 || y < 0 || x >= width || y >= height) return null;
    return (x, y);
  }
}

/// User-supplied scale for imported screenshots (image px per dp/pt). Always "estimated".
class UserScale {
  const UserScale(this.pxPerUnit, {this.unit = 'dp'});
  final double pxPerUnit;
  final String unit; // dp (Android) or pt (iOS)

  bool get valid => pxPerUnit.isFinite && pxPerUnit > 0;
  double toUnits(double px) => px / pxPerUnit;
}

/// Ruler result in image pixels (+ optional estimated logical units).
class Measurement {
  Measurement(this.a, this.b);

  final Pt a;
  final Pt b;

  double get dx => (b.x - a.x).abs();
  double get dy => (b.y - a.y).abs();
  double get width => dx;
  double get height => dy;
  double get diagonal => math.sqrt(dx * dx + dy * dy);
  double get left => math.min(a.x, b.x);
  double get top => math.min(a.y, b.y);

  static String fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  String summary({required bool rectangle, UserScale? scale}) {
    final base = rectangle
        ? 'W ${fmt(width)} × H ${fmt(height)} px · diagonal ${fmt(diagonal)} px'
        : 'Δx ${fmt(dx)} px · Δy ${fmt(dy)} px · distance ${fmt(diagonal)} px';
    if (scale == null || !scale.valid) return base;
    String u(double px) => fmt(scale.toUnits(px));
    final est = rectangle
        ? '≈ ${u(width)} × ${u(height)} ${scale.unit} (estimated)'
        : '≈ Δx ${u(dx)} · Δy ${u(dy)} ${scale.unit} (estimated)';
    return '$base\n$est';
  }
}

/// Alignment-grid geometry in image pixels.
class GridSpec {
  const GridSpec({this.mode = GridMode.spacing, this.spacingPx = 8, this.rows = 4, this.columns = 4});
  final GridMode mode;
  final double spacingPx;
  final int rows;
  final int columns;

  /// Vertical line x positions (excluding 0 and the right edge).
  List<double> verticalLines(double width) => _lines(width, mode == GridMode.spacing ? spacingPx : width / math.max(1, columns));

  /// Horizontal line y positions (excluding 0 and the bottom edge).
  List<double> horizontalLines(double height) => _lines(height, mode == GridMode.spacing ? spacingPx : height / math.max(1, rows));

  static List<double> _lines(double extent, double step) {
    if (step <= 0 || !step.isFinite || extent <= 0) return const [];
    final n = (extent / step).floor();
    if (n > 4000) return const []; // too dense to be useful: caller shows a hint
    return [for (var i = 1; i <= n; i++) if (i * step < extent - 1e-9) i * step];
  }

  /// Snaps [v] to the nearest grid line (or 0/extent edge) when within [tolerance] image px.
  double snap(double v, double extent, {required bool vertical, double tolerance = 6}) {
    final lines = [0.0, ...(vertical ? verticalLines(extent) : horizontalLines(extent)), extent];
    var best = v;
    var bestD = tolerance;
    for (final l in lines) {
      final d = (l - v).abs();
      if (d <= bestD) {
        best = l;
        bestD = d;
      }
    }
    return best;
  }
}

enum GridMode { spacing, rowsColumns }
