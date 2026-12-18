import 'dart:math' as math;

/// Touch-test bookkeeping (DEV-12): which grid cells were touched and how many pointers were down at
/// once. It only records what the touchscreen reported; it makes no calibration claim.
class TouchGrid {
  TouchGrid({required this.cols, required this.rows}) : assert(cols > 0 && rows > 0);

  final int cols;
  final int rows;
  final Set<int> touched = {};
  final Set<int> _active = {};
  int maxSimultaneous = 0;

  int get total => cols * rows;
  int get activePointers => _active.length;
  double get coverage => touched.length / total;
  bool get complete => touched.length == total;

  /// Cell index for a position inside an area of [width] x [height]; null when outside.
  int? cellAt(double x, double y, double width, double height) {
    if (width <= 0 || height <= 0 || x < 0 || y < 0 || x >= width || y >= height) return null;
    final c = math.min(cols - 1, (x / width * cols).floor());
    final r = math.min(rows - 1, (y / height * rows).floor());
    return r * cols + c;
  }

  /// Marks the cell under the pointer. Returns true when a new cell was touched.
  bool mark(double x, double y, double width, double height) {
    final i = cellAt(x, y, width, height);
    return i != null && touched.add(i);
  }

  void pointerDown(int pointer) {
    _active.add(pointer);
    maxSimultaneous = math.max(maxSimultaneous, _active.length);
  }

  void pointerUp(int pointer) => _active.remove(pointer);

  void reset() {
    touched.clear();
    _active.clear();
    maxSimultaneous = 0;
  }

  /// Grid dimensions giving roughly square cells of about [target] logical pixels.
  static (int, int) dimensionsFor(double width, double height, {double target = 48}) {
    final cols = math.max(3, (width / target).floor());
    final rows = math.max(3, (height / target).floor());
    return (cols, rows);
  }
}
