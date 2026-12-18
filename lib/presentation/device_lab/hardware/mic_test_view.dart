import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../widgets/device_widgets.dart';

enum MicState { idle, recording, recorded, playing, denied, error }

/// Microphone test: user-started recording of at most [maxDuration] into an app-private temp file, a
/// live level meter, local playback, and deletion on Discard / exit (default: nothing is kept).
class MicTestController extends GetxController with WidgetsBindingObserver {
  MicTestController({AudioRecorder? recorder, AudioPlayer? player}) : _recorderOverride = recorder, _playerOverride = player;

  static const maxDuration = Duration(seconds: 10);

  final AudioRecorder? _recorderOverride;
  final AudioPlayer? _playerOverride;
  AudioRecorder? _rec;
  AudioPlayer? _player;
  final state = MicState.idle.obs;
  final levelDb = (-160.0).obs;
  final peakDb = (-160.0).obs;
  final elapsed = Duration.zero.obs;
  final error = RxnString();
  String? _path;
  StreamSubscription<Amplitude>? _ampSub;
  StreamSubscription<void>? _doneSub;
  Timer? _timer;
  DateTime? _startedAt;

  AudioRecorder get rec => _rec ??= _recorderOverride ?? AudioRecorder();
  AudioPlayer get player => _player ??= _playerOverride ?? AudioPlayer();

  /// 0..1 meter position for a dBFS value (-60 dB floor).
  static double meter(double db) => ((db + 60) / 60).clamp(0.0, 1.0);

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final s = state;
    if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden) {
      // Interruption: release the microphone and stop playback.
      if (this.state.value == MicState.recording) stopRecording();
      if (this.state.value == MicState.playing) stopPlayback();
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _cleanup();
    super.onClose();
  }

  Future<void> _cleanup() async {
    _timer?.cancel();
    await _ampSub?.cancel();
    await _doneSub?.cancel();
    try {
      if (_rec != null && await _rec!.isRecording()) await _rec!.stop();
    } catch (_) {}
    try {
      await _rec?.dispose();
    } catch (_) {}
    try {
      await _player?.dispose();
    } catch (_) {}
    await discard();
  }

  Future<void> startRecording() async {
    error.value = null;
    try {
      if (!await rec.hasPermission()) {
        state.value = MicState.denied;
        return;
      }
      await discard();
      final dir = Directory('${(await getTemporaryDirectory()).path}/devlab_mic');
      await dir.create(recursive: true);
      final aac = await rec.isEncoderSupported(AudioEncoder.aacLc);
      final path = '${dir.path}/${Ids.uuid()}.${aac ? 'm4a' : 'wav'}';
      await rec.start(RecordConfig(encoder: aac ? AudioEncoder.aacLc : AudioEncoder.wav, numChannels: 1), path: path);
      _path = path;
      _startedAt = DateTime.now();
      elapsed.value = Duration.zero;
      peakDb.value = -160;
      state.value = MicState.recording;
      _ampSub = rec.onAmplitudeChanged(const Duration(milliseconds: 100)).listen((a) {
        levelDb.value = a.current.isFinite ? a.current : -160;
        if (levelDb.value > peakDb.value) peakDb.value = levelDb.value;
      });
      _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        final e = DateTime.now().difference(_startedAt!);
        elapsed.value = e;
        if (e >= maxDuration) stopRecording();
      });
    } catch (e) {
      Logger.logs('Mic start failed: $e', name: 'DeviceLab');
      state.value = MicState.error;
      error.value = 'Recording could not start. Another app may be using the microphone.';
    }
  }

  Future<void> stopRecording() async {
    _timer?.cancel();
    _timer = null;
    await _ampSub?.cancel();
    _ampSub = null;
    try {
      final p = await rec.stop();
      if (p != null) _path = p;
      state.value = _path != null && await File(_path!).exists() ? MicState.recorded : MicState.idle;
    } catch (e) {
      Logger.logs('Mic stop failed: $e', name: 'DeviceLab');
      state.value = MicState.error;
      error.value = 'The recording could not be finished.';
    }
    levelDb.value = -160;
  }

  Future<void> play() async {
    final p = _path;
    if (p == null) return;
    try {
      await _doneSub?.cancel();
      _doneSub = player.onPlayerComplete.listen((_) => state.value = MicState.recorded);
      await player.play(DeviceFileSource(p));
      state.value = MicState.playing;
    } catch (e) {
      Logger.logs('Playback failed: $e', name: 'DeviceLab');
      error.value = 'The recording could not be played.';
    }
  }

  Future<void> stopPlayback() async {
    try {
      await _player?.stop();
    } catch (_) {}
    if (state.value == MicState.playing) state.value = MicState.recorded;
  }

  /// Deletes the temporary recording.
  Future<void> discard() async {
    final p = _path;
    _path = null;
    if (state.value == MicState.recorded || state.value == MicState.playing) state.value = MicState.idle;
    if (p == null) return;
    try {
      await _player?.stop();
      final f = File(p);
      if (await f.exists()) await f.delete();
    } catch (e) {
      Logger.logs('Could not delete recording: $e', name: 'DeviceLab');
    }
  }
}

class MicTestBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(MicTestController());
  }
}

class MicTestView extends GetView<MicTestController> {
  const MicTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Microphone test',
      subtitle: 'Hardware tests · recording is discarded',
      body: Obx(() {
        final st = controller.state.value;
        final db = controller.levelDb.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DfBanner('Records up to ${MicTestController.maxDuration.inSeconds} seconds into a temporary file on this device, plays it back, and deletes it when you discard it or leave.'),
            const SizedBox(height: 12),
            if (st == MicState.denied)
              PermissionDeniedCard(what: 'Microphone', onRetry: controller.startRecording)
            else ...[
              if (st == MicState.error) ...[DfBanner(controller.error.value ?? 'Microphone error', tone: DfTone.error), const SizedBox(height: 12)],
              DfCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Input level', style: context.tt.titleSmall),
                    const SizedBox(height: 8),
                    Semantics(
                      label: 'Input level ${st == MicState.recording ? '${db.toStringAsFixed(0)} dBFS' : 'idle'}',
                      excludeSemantics: true,
                      child: LinearProgressIndicator(value: st == MicState.recording ? MicTestController.meter(db) : 0, minHeight: 12),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      st == MicState.recording
                          ? '${db <= -159 ? '—' : db.toStringAsFixed(0)} dBFS now · peak ${controller.peakDb.value <= -159 ? '—' : controller.peakDb.value.toStringAsFixed(0)} dBFS · ${controller.elapsed.value.inSeconds}/${MicTestController.maxDuration.inSeconds} s'
                          : 'Not recording',
                      style: context.tt.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (st != MicState.recording)
                  FilledButton.icon(onPressed: controller.startRecording, icon: const Icon(Icons.fiber_manual_record_rounded), label: Text(st == MicState.recorded ? 'Record again' : 'Start recording')),
                if (st == MicState.recording) FilledButton.icon(onPressed: controller.stopRecording, icon: const Icon(Icons.stop_rounded), label: const Text('Stop recording')),
                if (st == MicState.recorded) OutlinedButton.icon(onPressed: controller.play, icon: const Icon(Icons.play_arrow_rounded), label: const Text('Play back')),
                if (st == MicState.playing) OutlinedButton.icon(onPressed: controller.stopPlayback, icon: const Icon(Icons.stop_rounded), label: const Text('Stop playback')),
                if (st == MicState.recorded || st == MicState.playing)
                  TextButton.icon(onPressed: controller.discard, icon: const Icon(Icons.delete_outline_rounded), label: const Text('Discard')),
              ]),
            ],
            const SizedBox(height: 16),
            const ManualResultCard(testId: 'microphone', title: 'Microphone', question: 'Did the meter move and was your voice clear on playback?'),
          ],
        );
      }),
    );
  }
}
