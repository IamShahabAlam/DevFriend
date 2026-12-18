import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/device_lab/device_lab_repository.dart';
import '../../../domain/device_lab/apps_filter.dart';
import '../widgets/device_widgets.dart';

/// Sensors test: native sensor inventory (availability) plus live readings via sensors_plus while the
/// user has started them and this screen is in the foreground. Streams are cancelled on stop/exit/background.
class SensorsTestController extends GetxController with WidgetsBindingObserver {
  SensorsTestController({DeviceLabRepository? repository}) : repo = repository ?? DeviceLabRepository();

  final DeviceLabRepository repo;
  final inventory = <Map<String, dynamic>>[].obs;
  final inventoryError = RxnString();
  final running = false.obs;
  final readings = <String, String>{}.obs;
  final errors = <String, String>{}.obs;
  final _subs = <StreamSubscription<dynamic>>[];
  final _last = <String, DateTime>{};
  bool _resumeWhenBack = false;

  /// Live readings provided by sensors_plus (others are listed for availability only).
  static const liveTypes = ['accelerometer', 'userAccelerometer', 'gyroscope', 'magnetometer', 'barometer'];

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    loadInventory();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    stop();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_resumeWhenBack) start();
      _resumeWhenBack = false;
    } else if (running.value) {
      _resumeWhenBack = true;
      stop();
    }
  }

  Future<void> loadInventory() async {
    try {
      inventoryError.value = null;
      inventory.assignAll(await repo.sensors());
    } on DeviceReadException catch (e) {
      inventoryError.value = e.message;
    } catch (e) {
      Logger.logs('Sensor list failed: $e', name: 'DeviceLab');
      inventoryError.value = 'The sensor list could not be read.';
    }
  }

  bool? availableNative(String type) {
    final nativeType = type == 'barometer' ? 'pressure' : (type == 'userAccelerometer' ? 'linearAcceleration' : type);
    if (inventory.isEmpty) return null;
    final hits = inventory.where((s) => s['type'] == nativeType);
    if (hits.isEmpty) return null;
    return hits.any((s) => s['available'] == true);
  }

  void start() {
    stop();
    running.value = true;
    readings.clear();
    errors.clear();
    const period = SensorInterval.uiInterval;
    void listen<T>(String type, Stream<T> stream, String Function(T) fmt) {
      if (type != 'userAccelerometer' && availableNative(type) == false) {
        errors[type] = 'Not available on this device';
        return;
      }
      try {
        _subs.add(stream.listen(
          (e) {
            final now = DateTime.now();
            final last = _last[type];
            if (last != null && now.difference(last) < const Duration(milliseconds: 200)) return; // ~5 updates/s
            _last[type] = now;
            readings[type] = fmt(e);
          },
          onError: (Object e) => errors[type] = 'No readings: the sensor is unavailable',
          cancelOnError: true,
        ));
      } catch (e) {
        errors[type] = 'No readings: the sensor is unavailable';
      }
    }

    listen<AccelerometerEvent>('accelerometer', accelerometerEventStream(samplingPeriod: period), (e) => SensorUnits.xyz(e.x, e.y, e.z));
    listen<UserAccelerometerEvent>('userAccelerometer', userAccelerometerEventStream(samplingPeriod: period), (e) => SensorUnits.xyz(e.x, e.y, e.z));
    listen<GyroscopeEvent>('gyroscope', gyroscopeEventStream(samplingPeriod: period), (e) => SensorUnits.xyz(e.x, e.y, e.z, decimals: 3));
    listen<MagnetometerEvent>('magnetometer', magnetometerEventStream(samplingPeriod: period), (e) => SensorUnits.xyz(e.x, e.y, e.z, decimals: 1));
    listen<BarometerEvent>('barometer', barometerEventStream(samplingPeriod: period), (e) => e.pressure.toStringAsFixed(1));
  }

  void stop() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _last.clear();
    running.value = false;
  }
}

class SensorsTestBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(SensorsTestController());
  }
}

class SensorsTestView extends GetView<SensorsTestController> {
  const SensorsTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Sensors test',
      subtitle: 'Hardware tests · live while this screen is open',
      body: Obx(() => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const DfBanner('Readings start only when you tap Start and stop when you leave or switch apps. Nothing is recorded.'),
              const SizedBox(height: 12),
              controller.running.value
                  ? OutlinedButton.icon(onPressed: controller.stop, icon: const Icon(Icons.stop_rounded), label: const Text('Stop readings'))
                  : FilledButton.icon(onPressed: controller.start, icon: const Icon(Icons.sensors_rounded), label: const Text('Start live readings')),
              const DfSectionHeader('Live readings'),
              DfListGroup(children: [
                for (final t in SensorsTestController.liveTypes)
                  ListTile(
                    title: Text('${SensorUnits.label(t)} (${SensorUnits.units[t]})'),
                    subtitle: Text(
                      controller.errors[t] ?? controller.readings[t] ?? (controller.running.value ? 'Waiting for data…' : 'Not started'),
                      style: controller.readings[t] != null ? AppTheme.mono(context) : context.tt.bodySmall,
                    ),
                  ),
              ]),
              const SizedBox(height: 8),
              Text('Compass: the magnetometer gives the magnetic field in µT per axis; heading depends on device tilt and is not computed.', style: context.tt.bodySmall),
              const DfSectionHeader('Sensors reported by the system'),
              if (controller.inventoryError.value != null)
                DfBanner(controller.inventoryError.value!, tone: DfTone.error, action: 'Try again', onAction: controller.loadInventory)
              else if (controller.inventory.isEmpty)
                const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
              else
                DfListGroup(children: [
                  for (final s in controller.inventory)
                    ListTile(
                      title: Text(SensorUnits.label('${s['type']}')),
                      subtitle: Text(
                        s['available'] == true
                            ? [s['name'], s['vendor']].whereType<String>().where((x) => x.isNotEmpty).join(' · ')
                            : 'Not available on this device',
                        style: context.tt.bodySmall,
                      ),
                      trailing: DfStatusChip(s['available'] == true ? 'Available' : 'Not available', tone: s['available'] == true ? DfTone.success : DfTone.neutral),
                    ),
                ]),
              const SizedBox(height: 16),
              const ManualResultCard(testId: 'sensors', title: 'Sensors', question: 'Did the readings change as you moved and turned the device?'),
            ],
          )),
    );
  }
}

