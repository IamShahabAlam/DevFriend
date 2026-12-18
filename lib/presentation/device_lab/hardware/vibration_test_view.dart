import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:vibration/vibration.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../widgets/device_widgets.dart';

/// Vibration test: one short user-triggered vibration if the device reports a vibrator.
class VibrationTestController extends GetxController {
  final supported = RxnBool();
  final error = RxnString();

  @override
  void onInit() {
    super.onInit();
    check();
  }

  @override
  void onClose() {
    Vibration.cancel().catchError((Object _) {});
    super.onClose();
  }

  Future<void> check() async {
    try {
      supported.value = await Vibration.hasVibrator();
    } catch (e) {
      Logger.logs('hasVibrator failed: $e', name: 'DeviceLab');
      supported.value = false;
    }
  }

  Future<void> vibrate() async {
    error.value = null;
    try {
      await Vibration.vibrate(duration: 400);
    } catch (e) {
      Logger.logs('Vibrate failed: $e', name: 'DeviceLab');
      error.value = 'The system did not accept the vibration request.';
    }
  }
}

class VibrationTestBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(VibrationTestController());
  }
}

class VibrationTestView extends GetView<VibrationTestController> {
  const VibrationTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Vibration test',
      subtitle: 'Hardware tests · manual result',
      body: Obx(() {
        final s = controller.supported.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (s == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            if (s == false)
              const DfBanner('This device reports no vibration motor, or vibration is not available to apps.', title: 'Not supported', tone: DfTone.neutral),
            if (s == true) ...[
              const DfBanner('Vibrates once for 0.4 s. Silent or Do Not Disturb modes and battery saver can suppress vibration.'),
              const SizedBox(height: 12),
              if (controller.error.value != null) ...[DfBanner(controller.error.value!, tone: DfTone.error), const SizedBox(height: 12)],
              FilledButton.icon(onPressed: controller.vibrate, icon: const Icon(Icons.vibration_rounded), label: const Text('Vibrate')),
              const SizedBox(height: 16),
              const ManualResultCard(testId: 'vibration', title: 'Vibration', question: 'Did you feel the vibration?', passLabel: 'Felt it', failLabel: 'Nothing felt'),
            ],
          ],
        );
      }),
    );
  }
}
