import 'dart:async';

import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart' as ph;

import '../../../app/utils/custom_functions/logger.dart';
import '../../../domain/location_lab/geo.dart';

/// Real (device) location availability, reported honestly in the UI.
enum ActualLocStatus { ready, denied, deniedForever, serviceOff, unsupported, error }

extension ActualLocStatusText on ActualLocStatus {
  String get message => switch (this) {
        ActualLocStatus.ready => 'Location available',
        ActualLocStatus.denied => 'Location permission was not granted.',
        ActualLocStatus.deniedForever => 'Location permission is blocked. Allow it in the app settings.',
        ActualLocStatus.serviceOff => 'Device location is turned off.',
        ActualLocStatus.unsupported => 'Location is not available on this device.',
        ActualLocStatus.error => 'Location could not be read.',
      };
}

/// One real location fix. [isMocked] is the OS mock flag: while a mock session runs, "actual" readings
/// come from the mock provider and are labelled as such, never presented as physical location.
class ActualFix {
  const ActualFix({required this.point, required this.accuracyM, required this.time, this.isMocked = false, this.altitudeM, this.speedMps});
  final GeoPoint point;
  final double accuracyM;
  final DateTime time;
  final bool isMocked;
  final double? altitudeM;
  final double? speedMps;
}

/// Abstraction over the real location provider (geolocator) so widget tests can inject a fake.
abstract class ActualLocationSource {
  Future<ActualLocStatus> status();

  /// Requests the permission at the point of use (when-in-use only; never background).
  Future<ActualLocStatus> request();

  Future<ActualFix?> current();

  Stream<ActualFix> watch();

  Future<bool> openAppSettings();

  Future<bool> openLocationSettings();

  /// Android 13+: notification permission so the mock-session notification (with Stop) is visible.
  Future<bool> requestNotifications();
}

class GeolocatorLocationSource implements ActualLocationSource {
  @override
  Future<ActualLocStatus> status() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return ActualLocStatus.serviceOff;
      return _map(await Geolocator.checkPermission());
    } catch (e) {
      Logger.logs('Location status failed: $e');
      return ActualLocStatus.unsupported;
    }
  }

  @override
  Future<ActualLocStatus> request() async {
    try {
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      final mapped = _map(p);
      if (mapped != ActualLocStatus.ready) return mapped;
      if (!await Geolocator.isLocationServiceEnabled()) return ActualLocStatus.serviceOff;
      return ActualLocStatus.ready;
    } catch (e) {
      Logger.logs('Location permission request failed: $e');
      return ActualLocStatus.error;
    }
  }

  ActualLocStatus _map(LocationPermission p) => switch (p) {
        LocationPermission.always || LocationPermission.whileInUse => ActualLocStatus.ready,
        LocationPermission.denied => ActualLocStatus.denied,
        LocationPermission.deniedForever => ActualLocStatus.deniedForever,
        LocationPermission.unableToDetermine => ActualLocStatus.unsupported,
      };

  static ActualFix _fix(Position p) => ActualFix(
        point: GeoPoint(p.latitude, p.longitude),
        accuracyM: p.accuracy,
        time: p.timestamp.toUtc(),
        isMocked: p.isMocked,
        altitudeM: p.altitude == 0 ? null : p.altitude,
        speedMps: p.speed,
      );

  @override
  Future<ActualFix?> current() async {
    final p = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)));
    return _fix(p);
  }

  @override
  Stream<ActualFix> watch() => Geolocator.getPositionStream(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 0)).map(_fix);

  @override
  Future<bool> openAppSettings() async {
    try {
      return await Geolocator.openAppSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openLocationSettings() async {
    try {
      return await Geolocator.openLocationSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> requestNotifications() async {
    try {
      final s = await ph.Permission.notification.request();
      return s.isGranted;
    } catch (e) {
      Logger.logs('Notification permission request failed: $e');
      return false;
    }
  }
}
