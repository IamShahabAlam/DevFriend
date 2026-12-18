import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../domain/platform/contracts/device_source.dart';
import '../../../app/utils/custom_functions/logger.dart';

/// User-presentable failure of a device read.
class DeviceReadException implements Exception {
  DeviceReadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Controllers' only access to the native device bridge ([DeviceSource]). Converts platform errors into
/// [DeviceReadException] with a human message.
class DeviceLabRepository {
  DeviceLabRepository([DeviceSource? source]) : _source = source ?? Get.find<DeviceSource>();

  final DeviceSource _source;

  Future<List<DeviceSection>> snapshot(List<String> ids) => _guard('snapshot', () => _source.snapshot(ids));

  Future<List<InstalledApp>> installedApps() => _guard('installedApps', _source.installedApps);

  Future<List<Map<String, dynamic>>> sensors() => _guard('sensors', _source.sensors);

  /// False when the screen cannot be opened (the UI then shows instructions); never throws.
  Future<bool> openSettings(SettingsTarget target, {String? packageName}) async {
    try {
      return await _source.openSettings(target, packageName: packageName);
    } catch (e) {
      Logger.logs('openSettings($target) failed: $e', name: 'DeviceLab');
      return false;
    }
  }

  Future<T> _guard<T>(String what, Future<T> Function() call) async {
    try {
      return await call();
    } on MissingPluginException {
      throw DeviceReadException('Device information is not available in this build.');
    } on PlatformException catch (e) {
      Logger.logs('$what failed: ${e.code} ${e.message}', name: 'DeviceLab');
      throw DeviceReadException('The system could not provide device information (${e.message ?? e.code}).');
    } on DeviceReadException {
      rethrow;
    } catch (e) {
      Logger.logs('$what failed: $e', name: 'DeviceLab');
      throw DeviceReadException('Device information could not be read. Try Refresh.');
    }
  }
}
