import 'package:intl/intl.dart';

/// Locale-aware display formatting. Store raw values; format only for display.
class Format {
  Format._();

  /// Bytes as decimal (kB/MB/GB, 1000) or binary (KiB/MiB/GiB, 1024), always explicitly labelled.
  static String bytes(num bytes, {bool binary = false, int decimals = 1}) {
    if (bytes < 0) return 'Unavailable';
    final base = binary ? 1024 : 1000;
    final units = binary ? ['B', 'KiB', 'MiB', 'GiB', 'TiB'] : ['B', 'kB', 'MB', 'GB', 'TB'];
    var v = bytes.toDouble();
    var i = 0;
    while (v >= base && i < units.length - 1) {
      v /= base;
      i++;
    }
    return i == 0 ? '${v.toInt()} B' : '${v.toStringAsFixed(decimals)} ${units[i]}';
  }

  /// Throughput in bits per second, displayed in Mbps or Kbps (decimal network units, 1 Mbps = 1000 Kbps).
  static String bitrate(double bitsPerSecond, {String unit = 'Mbps', int decimals = 2}) {
    if (unit == 'Kbps') return '${(bitsPerSecond / 1000).toStringAsFixed(0)} Kbps';
    return '${(bitsPerSecond / 1e6).toStringAsFixed(decimals)} Mbps';
  }

  static String duration(Duration d) {
    if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min';
    if (d.inMinutes > 0) return '${d.inMinutes} min ${d.inSeconds % 60} s';
    if (d.inSeconds > 0) return '${d.inSeconds} s';
    return '${d.inMilliseconds} ms';
  }

  /// Local date/time for a UTC timestamp.
  /// "1 request", "2 requests".
  static String count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';

  static String dateTime(DateTime utc) => DateFormat.yMMMd().add_Hms().format(utc.toLocal());

  static String relative(DateTime utc) {
    final d = DateTime.now().toUtc().difference(utc.toUtc());
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }
}
