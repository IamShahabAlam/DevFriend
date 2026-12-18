import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/services/device_lab/hardware_results.dart';
import 'camera_test_view.dart';
import 'display_test_view.dart';
import 'mic_test_view.dart';
import 'sensors_test_view.dart';
import 'speaker_test_view.dart';
import 'touch_test_view.dart';
import 'vibration_test_view.dart';

class HardwareTestDef {
  const HardwareTestDef(this.id, this.title, this.subtitle, this.icon, this.open);
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final void Function() open;
}

/// DEV-S04 selector. Each test is its own route (`/dev/hardware/<id>`) whose controller releases the
/// camera/microphone/sensors when the route closes or the app goes to the background.
class HardwareHubController extends GetxController {
  static String routeOf(String id) => '${PageNames.devHardware}/$id';

  final tests = <HardwareTestDef>[
    HardwareTestDef('touch', 'Touchscreen', 'Draw across a grid; multi-touch count', Icons.touch_app_outlined,
        () => Get.to<void>(() => const TouchTestView(), binding: TouchTestBinding(), routeName: routeOf('touch'))),
    HardwareTestDef('display', 'Display colors', 'Full-screen patterns to spot dead pixels', Icons.palette_outlined,
        () => Get.to<void>(() => const DisplayTestView(), binding: DisplayTestBinding(), routeName: routeOf('display'))),
    HardwareTestDef('camera', 'Camera', 'Front/rear preview with consent; captures discarded', Icons.photo_camera_outlined,
        () => Get.to<void>(() => const CameraTestView(), binding: CameraTestBinding(), routeName: routeOf('camera'))),
    HardwareTestDef('microphone', 'Microphone', 'Short recording, level meter, playback', Icons.mic_none_rounded,
        () => Get.to<void>(() => const MicTestView(), binding: MicTestBinding(), routeName: routeOf('microphone'))),
    HardwareTestDef('speaker', 'Speaker', 'Test tone at your current volume', Icons.volume_up_outlined,
        () => Get.to<void>(() => const SpeakerTestView(), binding: SpeakerTestBinding(), routeName: routeOf('speaker'))),
    HardwareTestDef('sensors', 'Sensors', 'Accelerometer, gyroscope, compass and more', Icons.explore_outlined,
        () => Get.to<void>(() => const SensorsTestView(), binding: SensorsTestBinding(), routeName: routeOf('sensors'))),
    HardwareTestDef('vibration', 'Vibration', 'Short vibration if supported', Icons.vibration_rounded,
        () => Get.to<void>(() => const VibrationTestView(), binding: VibrationTestBinding(), routeName: routeOf('vibration'))),
  ];
}

class HardwareHubBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(HardwareHubController());
  }
}

class HardwareHubView extends GetView<HardwareHubController> {
  const HardwareHubView({super.key});

  @override
  Widget build(BuildContext context) {
    final results = HardwareResults.to;
    return DfPage(
      title: 'Hardware tests',
      toolId: 'dev.hardware',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DfSectionHeader('Choose a test', padding: EdgeInsets.fromLTRB(0, 4, 0, 10)),
          Obx(() => DfListGroup(children: [
                for (final t in controller.tests)
                  DfTile(
                    title: t.title,
                    subtitle: results.results[t.id] == null ? t.subtitle : '${t.subtitle}\nYour result: ${results.results[t.id]!.label}',
                    leading: DfIconBadge(t.icon, module: 'DEV'),
                    onTap: t.open,
                  ),
              ])),
          const SizedBox(height: 12),
          const DfBanner(
            'Tests run only when you start them. Camera, microphone and sensors are released when you leave a test or the app goes to the background. '
            'Results are what you report; DevFriend does not judge hardware automatically. Recordings and photos are discarded.',
            icon: Icons.verified_user_outlined,
          ),
        ],
      ),
    );
  }
}
