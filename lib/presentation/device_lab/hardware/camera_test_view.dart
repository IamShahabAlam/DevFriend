import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../widgets/device_widgets.dart';

enum CamState { idle, starting, ready, denied, blocked, noCamera, error }

/// Camera test: local preview after the user taps Start (the OS asks for permission then). A test
/// capture is shown once and deleted on Discard, on exit, or when another capture replaces it.
class CameraTestController extends GetxController with WidgetsBindingObserver {
  final cameras = <CameraDescription>[].obs;
  final selected = Rxn<CameraDescription>();
  final state = CamState.idle.obs;
  final error = RxnString();
  final captured = RxnString();
  final busy = false.obs;
  CameraController? cam;
  bool _wanted = false;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _wanted = false;
    _release();
    discard();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final s = state;
    if (s == AppLifecycleState.inactive || s == AppLifecycleState.paused || s == AppLifecycleState.hidden) {
      // Interruption: free the camera for other apps. Not while starting: the permission dialog also
      // makes the app inactive.
      if (this.state.value == CamState.ready) {
        _release();
        this.state.value = CamState.idle;
      }
    } else if (s == AppLifecycleState.resumed && _wanted && selected.value != null && this.state.value == CamState.idle) {
      _open(selected.value!);
    }
  }

  Future<void> start() async {
    _wanted = true;
    state.value = CamState.starting;
    error.value = null;
    try {
      if (cameras.isEmpty) cameras.assignAll(await availableCameras());
      if (cameras.isEmpty) {
        state.value = CamState.noCamera;
        return;
      }
      selected.value ??= cameras.firstWhereOrNull((c) => c.lensDirection == CameraLensDirection.back) ?? cameras.first;
      await _open(selected.value!);
    } on CameraException catch (e) {
      _handle(e);
    } catch (e) {
      Logger.logs('Camera start failed: $e', name: 'DeviceLab');
      state.value = CamState.error;
      error.value = 'The camera could not be started.';
    }
  }

  Future<void> switchTo(CameraDescription d) async {
    selected.value = d;
    if (_wanted) await _open(d);
  }

  Future<void> _open(CameraDescription d) async {
    await _release();
    state.value = CamState.starting;
    final c = CameraController(d, ResolutionPreset.medium, enableAudio: false);
    cam = c;
    try {
      await c.initialize();
      if (cam != c) return; // replaced meanwhile
      state.value = CamState.ready;
    } on CameraException catch (e) {
      await _release();
      _handle(e);
    } catch (e) {
      await _release();
      Logger.logs('Camera open failed: $e', name: 'DeviceLab');
      state.value = CamState.error;
      error.value = 'The camera could not be opened. Another app may be using it.';
    }
  }

  void _handle(CameraException e) {
    Logger.logs('Camera error ${e.code}: ${e.description}', name: 'DeviceLab');
    if (e.code.contains('WithoutPrompt') || e.code.contains('Restricted')) {
      state.value = CamState.blocked;
    } else if (e.code.contains('AccessDenied') || e.code.toLowerCase().contains('permission')) {
      state.value = CamState.denied;
    } else {
      state.value = CamState.error;
      error.value = e.description ?? 'The camera reported an error (${e.code}).';
    }
  }

  Future<void> capture() async {
    final c = cam;
    if (c == null || !c.value.isInitialized || busy.value) return;
    busy.value = true;
    try {
      final f = await c.takePicture();
      await discard();
      captured.value = f.path;
    } catch (e) {
      Logger.logs('Capture failed: $e', name: 'DeviceLab');
      error.value = 'The test photo could not be taken.';
    } finally {
      busy.value = false;
    }
  }

  /// Deletes the test capture (default: nothing is kept).
  Future<void> discard() async {
    final p = captured.value;
    captured.value = null;
    if (p == null) return;
    try {
      final f = File(p);
      if (await f.exists()) await f.delete();
    } catch (e) {
      Logger.logs('Could not delete capture: $e', name: 'DeviceLab');
    }
  }

  Future<void> stop() async {
    _wanted = false;
    await _release();
    await discard();
    state.value = CamState.idle;
  }

  Future<void> _release() async {
    final c = cam;
    cam = null;
    if (c == null) return;
    try {
      await c.dispose();
    } catch (e) {
      Logger.logs('Camera dispose failed: $e', name: 'DeviceLab');
    }
  }

  String lensLabel(CameraDescription d) => switch (d.lensDirection) {
        CameraLensDirection.front => 'Front',
        CameraLensDirection.back => 'Rear',
        CameraLensDirection.external => 'External',
      };
}

class CameraTestBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(CameraTestController());
  }
}

class CameraTestView extends GetView<CameraTestController> {
  const CameraTestView({super.key});

  @override
  Widget build(BuildContext context) {
    return DfPage(
      title: 'Camera test',
      subtitle: 'Hardware tests · local preview only',
      body: Obx(() {
        final st = controller.state.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const DfBanner('The preview stays on this device. A test photo is shown once and deleted when you discard it or leave this screen.'),
            const SizedBox(height: 12),
            if (st == CamState.idle) FilledButton.icon(onPressed: controller.start, icon: const Icon(Icons.photo_camera_outlined), label: const Text('Start camera preview')),
            if (st == CamState.starting) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            if (st == CamState.denied || st == CamState.blocked) PermissionDeniedCard(what: 'Camera', permanently: st == CamState.blocked, onRetry: controller.start),
            if (st == CamState.noCamera) const DfEmptyState(icon: Icons.no_photography_outlined, title: 'No camera found', message: 'The system reports no camera on this device.'),
            if (st == CamState.error) DfBanner(controller.error.value ?? 'Camera error', tone: DfTone.error, action: 'Try again', onAction: controller.start),
            if (controller.cameras.length > 1 && st != CamState.denied && st != CamState.blocked) ...[
              const SizedBox(height: 12),
              DfChoiceChips<CameraDescription>(
                values: controller.cameras,
                selected: controller.selected.value,
                label: (d) => '${controller.lensLabel(d)} · ${d.name}',
                onSelected: controller.switchTo,
              ),
            ],
            if (st == CamState.ready && controller.cam != null) ...[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(DfTokens.rMedium),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.55),
                  child: Semantics(label: 'Live camera preview', child: CameraPreview(controller.cam!)),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(onPressed: controller.busy.value ? null : controller.capture, icon: const Icon(Icons.camera_rounded), label: const Text('Take test photo')),
                OutlinedButton.icon(onPressed: controller.stop, icon: const Icon(Icons.stop_rounded), label: const Text('Stop camera')),
              ]),
            ],
            if (controller.captured.value != null) ...[
              const SizedBox(height: 12),
              Text('Test photo (not saved)', style: context.tt.titleSmall),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(DfTokens.rMedium),
                child: Image.file(File(controller.captured.value!), height: 200, fit: BoxFit.contain, semanticLabel: 'Test photo'),
              ),
              const SizedBox(height: 8),
              Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: controller.discard, icon: const Icon(Icons.delete_outline_rounded), label: const Text('Discard photo'))),
            ],
            const SizedBox(height: 16),
            const ManualResultCard(testId: 'camera', title: 'Camera', question: 'Was the preview clear and did the test photo look right?'),
          ],
        );
      }),
    );
  }
}
