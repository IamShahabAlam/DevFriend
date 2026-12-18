import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/device_lab/wav_tone.dart';
import '../widgets/device_widgets.dart';

/// Speaker test: a synthesized sine tone (moderate amplitude, fade in/out) played at the device's current
/// media volume, stoppable at any time. The temporary WAV file is deleted on exit.
class SpeakerTestController extends GetxController with WidgetsBindingObserver {
  static const frequencies = [440.0, 1000.0];
  static const toneLength = Duration(seconds: 3);

  final frequency = 440.0.obs;
  final playing = false.obs;
  final error = RxnString();
  AudioPlayer? _player;
  StreamSubscription<void>? _done;
  File? _file;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final s = state;
    if (s != AppLifecycleState.resumed && playing.value) stop();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _done?.cancel();
    _player?.dispose();
    _deleteFile();
    super.onClose();
  }

  Future<void> play() async {
    error.value = null;
    try {
      await stop();
      final bytes = WavTone.sine(frequency: frequency.value, duration: toneLength);
      final dir = Directory('${(await getTemporaryDirectory()).path}/devlab_tone');
      await dir.create(recursive: true);
      await _deleteFile();
      final f = File('${dir.path}/tone_${frequency.value.toInt()}.wav');
      await f.writeAsBytes(bytes, flush: true);
      _file = f;
      final p = _player ??= AudioPlayer();
      await _done?.cancel();
      _done = p.onPlayerComplete.listen((_) => playing.value = false);
      await p.setVolume(1.0); // relative to the current system media volume
      await p.play(DeviceFileSource(f.path));
      playing.value = true;
    } catch (e) {
      Logger.logs('Tone playback failed: $e', name: 'DeviceLab');
      playing.value = false;
      error.value = 'The test tone could not be played.';
    }
  }

  Future<void> stop() async {
    try {
      await _player?.stop();
    } catch (_) {}
    playing.value = false;
  }

  Future<void> _deleteFile() async {
    final f = _file;
    _file = null;
    try {
      if (f != null && await f.exists()) await f.delete();
    } catch (_) {}
  }
}

class SpeakerTestBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(SpeakerTestController());
  }
}

class SpeakerTestView extends GetView<SpeakerTestController> {
  const SpeakerTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Speaker test',
      subtitle: 'Hardware tests · manual result',
      body: Obx(() => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const DfBanner('Plays a 3-second tone at your current media volume. Lower the volume first if you are in a quiet place; Stop ends it immediately.'),
              const SizedBox(height: 12),
              Text('Tone', style: context.tt.titleSmall),
              const SizedBox(height: 6),
              DfChoiceChips<double>(
                values: SpeakerTestController.frequencies,
                selected: controller.frequency.value,
                label: (f) => '${f.toInt()} Hz',
                onSelected: (f) => controller.frequency.value = f,
              ),
              const SizedBox(height: 12),
              if (controller.error.value != null) ...[DfBanner(controller.error.value!, tone: DfTone.error), const SizedBox(height: 12)],
              controller.playing.value
                  ? FilledButton.icon(onPressed: controller.stop, icon: const Icon(Icons.stop_rounded), label: const Text('Stop tone'))
                  : FilledButton.icon(onPressed: controller.play, icon: const Icon(Icons.volume_up_rounded), label: const Text('Play test tone')),
              const SizedBox(height: 16),
              const ManualResultCard(testId: 'speaker', title: 'Speaker', question: 'Could you hear the tone clearly?', passLabel: 'Audible', failLabel: 'Not audible'),
            ],
          )),
    );
  }
}
