import '../../../core/platform/contracts/device_source.dart';

/// Local search over the visible app list (DEV-10): label or package name, case-insensitive.
class AppsFilter {
  AppsFilter._();

  static List<InstalledApp> apply(List<InstalledApp> apps, String query, {bool includeSystem = true}) {
    final q = query.trim().toLowerCase();
    return [
      for (final a in apps)
        if ((includeSystem || !a.isSystem) && (q.isEmpty || a.label.toLowerCase().contains(q) || a.packageName.toLowerCase().contains(q))) a,
    ];
  }

  /// Short Android permission name ("android.permission.CAMERA" -> "CAMERA").
  static String shortPermission(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 || i == name.length - 1 ? name : name.substring(i + 1);
  }
}

/// Units and labels for live sensor readings (sensors_plus reports SI units).
class SensorUnits {
  SensorUnits._();

  static const units = {
    'accelerometer': 'm/s²',
    'userAccelerometer': 'm/s²',
    'gyroscope': 'rad/s',
    'magnetometer': 'µT',
    'barometer': 'hPa',
  };

  static const labels = {
    'accelerometer': 'Accelerometer',
    'gyroscope': 'Gyroscope',
    'magnetometer': 'Magnetometer (compass)',
    'proximity': 'Proximity',
    'light': 'Ambient light',
    'pressure': 'Barometer',
    'gravity': 'Gravity',
    'linearAcceleration': 'Linear acceleration',
    'rotationVector': 'Rotation vector',
    'stepCounter': 'Step counter',
    'ambientTemperature': 'Ambient temperature',
    'relativeHumidity': 'Humidity',
    'barometer': 'Barometer',
    'userAccelerometer': 'Accelerometer without gravity',
  };

  static String label(String type) => labels[type] ?? type;

  static String xyz(double x, double y, double z, {int decimals = 2}) =>
      'x ${x.toStringAsFixed(decimals)} · y ${y.toStringAsFixed(decimals)} · z ${z.toStringAsFixed(decimals)}';
}
