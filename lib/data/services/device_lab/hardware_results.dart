import 'package:get/get.dart';

import '../../../domain/device_lab/device_report.dart';

/// Manual hardware-test outcomes of this app session (in memory only; offered to the report).
/// Only what the user explicitly marked is recorded.
class HardwareResults extends GetxService {
  static HardwareResults get to => Get.isRegistered<HardwareResults>() ? Get.find() : Get.put(HardwareResults(), permanent: true);

  final results = <String, ManualTestResult>{}.obs;

  void record(String testId, String title, {required bool passed, required String label}) {
    results[testId] = ManualTestResult(testId: testId, title: title, passed: passed, label: label, at: DateTime.now().toUtc());
  }

  void clear(String testId) => results.remove(testId);

  List<ManualTestResult> get all => results.values.toList();
}
