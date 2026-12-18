/// Contract between Device Lab (Dart) and native device APIs (Kotlin `devfriend/device`, Swift on iOS).
/// Every value carries its source; unknown/blocked values are explicit, never guessed (spec §8.2).
library;

enum FieldSource { system, application, external, unavailable, restricted }

class DeviceField {
  const DeviceField({required this.key, required this.label, this.value, this.unit, this.source = FieldSource.system, this.sensitive = false, this.note});

  final String key; // stable id, e.g. "os.version"
  final String label;
  final Object? value; // String/num/bool; null when unavailable/restricted
  final String? unit; // "bytes", "%", "°C", "mAh", "Hz", "dpi" ...
  final FieldSource source;
  final bool sensitive; // excluded from reports unless opted in (IMEI/serial/MAC/IP/SSID)
  final String? note; // why unavailable/restricted, or explanation

  factory DeviceField.fromMap(Map m) => DeviceField(
        key: m['key'] as String,
        label: m['label'] as String,
        value: m['value'],
        unit: m['unit'] as String?,
        source: FieldSource.values.byName(m['source'] as String? ?? 'system'),
        sensitive: m['sensitive'] as bool? ?? false,
        note: m['note'] as String?,
      );
}

/// Canonical section ids and the field keys both sides must use. Native code may add more fields
/// (key = `<section>.<name>`), the UI renders any field generically; the keys below are the ones the
/// UI relies on for overview cards, units and calculations. Byte values are raw bytes (int), percentages
/// 0-100, temperatures °C, frequencies Hz/MHz as stated by `unit`.
class DeviceKeys {
  DeviceKeys._();

  static const sections = ['system', 'memory', 'storage', 'battery', 'cpu', 'network', 'display', 'identifiers', 'developer', 'updates'];

  // system
  static const manufacturer = 'system.manufacturer';
  static const brand = 'system.brand';
  static const model = 'system.model';
  static const device = 'system.device';
  static const osName = 'system.osName'; // "Android" / "iOS"
  static const osVersion = 'system.osVersion'; // "15"
  static const sdkInt = 'system.sdkInt'; // Android API level
  static const buildId = 'system.buildId';
  static const securityPatch = 'system.securityPatch';
  static const appVersion = 'system.appVersion';
  static const locale = 'system.locale';
  static const timeZone = 'system.timeZone';
  // memory
  static const ramTotal = 'memory.total'; // bytes
  static const ramAvailable = 'memory.available'; // bytes
  static const lowMemory = 'memory.lowMemory'; // bool
  static const lowMemoryThreshold = 'memory.threshold'; // bytes
  static const appMemory = 'memory.appPss'; // bytes, this app only
  // storage (internal app-accessible filesystem)
  static const storageTotal = 'storage.total'; // bytes
  static const storageAvailable = 'storage.available'; // bytes
  static const storageScope = 'storage.scope'; // human description of the filesystem measured
  // battery
  static const batteryLevel = 'battery.level'; // %
  static const batteryCharging = 'battery.charging'; // bool
  static const batteryPlugged = 'battery.plugged'; // "AC"/"USB"/"Wireless"/"Unplugged"
  static const batteryStatus = 'battery.status';
  static const batteryHealth = 'battery.health'; // OS category, never a %
  static const batteryTemperature = 'battery.temperature'; // °C
  static const batteryVoltage = 'battery.voltage'; // mV
  static const batteryCycleCount = 'battery.cycleCount';
  static const powerSave = 'battery.powerSave'; // bool
  // cpu / thermal
  static const abis = 'cpu.abis'; // "arm64-v8a, armeabi-v7a"
  static const cores = 'cpu.cores';
  static const hardware = 'cpu.hardware'; // Build.HARDWARE / SOC_MODEL where available
  static const thermalStatus = 'cpu.thermalStatus'; // "None"/"Light"/... or iOS thermalState
  // network
  static const transport = 'network.transport'; // "Wi-Fi"/"Cellular"/"Ethernet"/"VPN"/"None"
  static const validated = 'network.validated'; // bool: OS-validated internet
  static const metered = 'network.metered'; // bool
  static const ipv4 = 'network.ipv4'; // sensitive
  static const ipv6 = 'network.ipv6'; // sensitive
  static const dns = 'network.dns';
  static const gateway = 'network.gateway';
  static const ssid = 'network.ssid'; // sensitive; restricted without location permission
  static const signal = 'network.signal'; // dBm
  static const linkDown = 'network.linkDownKbps';
  static const linkUp = 'network.linkUpKbps';
  // display
  static const widthPx = 'display.widthPx';
  static const heightPx = 'display.heightPx';
  static const density = 'display.density'; // scale factor
  static const densityDpi = 'display.densityDpi';
  static const refreshRate = 'display.refreshRate'; // Hz
  static const fontScale = 'display.fontScale';
  static const orientation = 'display.orientation';
  static const hdr = 'display.hdr';
  // developer
  static const developerOptions = 'developer.enabled'; // bool or restricted
  static const usbDebugging = 'developer.adb'; // bool or restricted
  // updates
  static const lastUpdateNote = 'updates.note';
}

/// One section of a snapshot (ids in [DeviceKeys.sections]).
class DeviceSection {
  const DeviceSection(this.id, this.fields);
  final String id;
  final List<DeviceField> fields;

  DeviceField? field(String key) {
    for (final f in fields) {
      if (f.key == key) return f;
    }
    return null;
  }
}

class InstalledApp {
  const InstalledApp({required this.packageName, required this.label, this.versionName, this.versionCode, this.targetSdk, this.minSdk, this.firstInstallMs, this.lastUpdateMs, this.isSystem = false, this.permissions = const []});
  final String packageName;
  final String label;
  final String? versionName;
  final int? versionCode;
  final int? targetSdk;
  final int? minSdk;
  final int? firstInstallMs;
  final int? lastUpdateMs;
  final bool isSystem;
  final List<AppPermission> permissions;

  factory InstalledApp.fromMap(Map m) => InstalledApp(
        packageName: m['packageName'] as String,
        label: m['label'] as String,
        versionName: m['versionName'] as String?,
        versionCode: (m['versionCode'] as num?)?.toInt(),
        targetSdk: m['targetSdk'] as int?,
        minSdk: m['minSdk'] as int?,
        firstInstallMs: (m['firstInstallMs'] as num?)?.toInt(),
        lastUpdateMs: (m['lastUpdateMs'] as num?)?.toInt(),
        isSystem: m['isSystem'] as bool? ?? false,
        permissions: [for (final p in (m['permissions'] as List? ?? const [])) AppPermission.fromMap(p as Map)],
      );
}

class AppPermission {
  const AppPermission(this.name, this.granted);
  final String name;
  final bool granted;
  factory AppPermission.fromMap(Map m) => AppPermission(m['name'] as String, m['granted'] as bool? ?? false);
}

/// Settings targets for [DeviceSource.openSettings] (DEV-02, DEV-13, UI-10, UI-11).
enum SettingsTarget { developer, wirelessDebugging, appDetails, display, fontSize, accessibility, locale, date, about, systemUpdate, battery, storage, wifi, network, location }

abstract class DeviceSource {
  /// Reads the requested sections on demand (no background polling).
  Future<List<DeviceSection>> snapshot(List<String> sectionIds);

  /// Visible launchable apps with public package information (Android; own app only on iOS).
  Future<List<InstalledApp>> installedApps();

  /// Opens a settings screen if resolvable. Returns false when not available on this device/OS
  /// (caller shows step-by-step instructions instead).
  Future<bool> openSettings(SettingsTarget target, {String? packageName});

  /// Sensor list with availability (accelerometer, gyroscope, magnetometer, proximity, light, pressure…).
  Future<List<Map<String, dynamic>>> sensors();
}
