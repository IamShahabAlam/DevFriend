import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../domain/platform/capability.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/services/location_lab/actual_location.dart';
import '../../data/services/location_lab/location_session.dart';
import 'widgets/loc_widgets.dart';

/// LOC-S07: mock-location setup guide (Developer options → Select mock location app → DevFriend),
/// prerequisites with real status, retry, and the iOS fallback.
class LocationSetupController extends GetxController with WidgetsBindingObserver {
  final svc = LocationSessionService.to;
  final checking = false.obs;
  final locStatus = Rxn<ActualLocStatus>();

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    check();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) check(); // the user may have changed developer options
  }

  Future<void> check() async {
    checking.value = true;
    try {
      await svc.refreshCapability();
      locStatus.value = await Get.find<ActualLocationSource>().status();
    } finally {
      checking.value = false;
    }
  }

  Capability? get cap => svc.capability.value;

  bool get mockAppSelected {
    final c = cap;
    if (c == null) return false;
    if (c.status == CapabilityStatus.available || c.status == CapabilityStatus.running) return true;
    return c.status == CapabilityStatus.setupRequired && c.action != LocActions.devOptions;
  }

  /// Developer options are on: the engine reports "not selected" rather than "Developer options are off".
  bool get devOptionsOn {
    final c = cap;
    if (c == null) return false;
    if (mockAppSelected) return true;
    return c.status == CapabilityStatus.setupRequired && !(c.reason ?? '').startsWith('Developer options are off');
  }

  Future<void> openDeveloperOptions() async {
    final ok = await svc.engine.openDeveloperOptions();
    if (!ok) {
      DfFeedback.toast('Developer options could not be opened directly. In Settings > About phone, tap Build number seven times, then open System > Developer options.');
    }
  }

  Future<void> grantLocation() async {
    final src = Get.find<ActualLocationSource>();
    final st = await src.request();
    locStatus.value = st;
    if (st == ActualLocStatus.deniedForever) await src.openAppSettings();
    await check();
  }
}

class LocationSetupBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(LocationSetupController());
  }
}

class LocationSetupView extends GetView<LocationSetupController> {
  const LocationSetupView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      final cap = c.cap;
      final unsupported = cap?.status == CapabilityStatus.notSupported;
      final ready = cap != null && (cap.status == CapabilityStatus.available || cap.status == CapabilityStatus.running);
      return DfPage(
        title: 'Mock location setup',
        subtitle: 'Location Lab',
        bottom: DfPrimaryBar(children: [
          if (unsupported)
            FilledButton.icon(onPressed: () => Get.offNamed(PageNames.locRoute), icon: const Icon(Icons.visibility_outlined), label: const Text('Open route preview'))
          else if (ready)
            FilledButton.icon(onPressed: () => Get.back(), icon: const Icon(Icons.check_rounded), label: const Text('Ready: go back'))
          else
            FilledButton.icon(onPressed: c.checking.value ? null : c.check, icon: const Icon(Icons.refresh_rounded), label: const Text('Check again')),
        ]),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (cap == null)
              const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
            else
              DfCapabilityBanner(cap, feature: 'Mock location'),
            const SizedBox(height: 16),
            if (unsupported) ..._ios(context) else ..._android(context),
          ],
        ),
      );
    });
  }

  List<Widget> _android(BuildContext context) {
    final c = controller;
    final cap = c.cap;
    final selected = c.mockAppSelected;
    final locOk = c.locStatus.value == ActualLocStatus.ready || c.locStatus.value == ActualLocStatus.serviceOff;
    final needsLocation = cap?.status == CapabilityStatus.setupRequired && cap?.action == LocActions.grantLocation;
    Widget step(int n, String title, String body, {required bool done, String? action, VoidCallback? onAction, bool manual = true}) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text('$n. $title', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  LocStatusChip(done ? 'Done' : (manual ? 'Manual step' : 'Needed'), tone: done ? DfTone.success : DfTone.warning, icon: done ? Icons.check_rounded : null),
                ]),
                const SizedBox(height: 6),
                Text(body, style: context.tt.bodyMedium),
                if (action != null && !done) ...[
                  const SizedBox(height: 8),
                  Align(alignment: Alignment.centerLeft, child: OutlinedButton(onPressed: onAction, child: Text(action))),
                ],
              ],
            ),
          ),
        );
    return [
      Text('One-time Android developer setup. Use mock locations only with apps you are authorised to test. Android marks mock fixes, and DevFriend never hides that flag.',
          style: context.tt.bodyMedium),
      const SizedBox(height: 16),
      step(1, 'Enable Developer options', 'Open Settings > About phone and tap Build number seven times (wording varies by manufacturer). DevFriend cannot do this for you.',
          done: c.devOptionsOn, action: 'Open developer options', onAction: c.openDeveloperOptions),
      step(2, 'Select DevFriend as mock location app', 'In Developer options, find "Select mock location app" and choose DevFriend. Come back here; the status updates automatically.',
          done: selected, action: 'Open developer options', onAction: c.openDeveloperOptions),
      step(3, 'Allow location while in use', 'Android requires location permission for the mock-location foreground service on recent versions. Background location is never requested.',
          done: locOk && !needsLocation, action: 'Grant location permission', onAction: c.grantLocation, manual: false),
      const DfBanner(
        'To undo later: Developer options > Select mock location app > Nothing. Stopping a DevFriend session removes its test providers, but DevFriend never changes developer settings itself.',
        tone: DfTone.info,
      ),
      const SizedBox(height: DfTokens.s16),
    ];
  }

  List<Widget> _ios(BuildContext context) => [
        Text('iOS does not let apps replace the system location for other apps.', style: context.tt.titleMedium),
        const SizedBox(height: 8),
        Text(
          'What works here: route building, playback preview, geofence math with your real location, saved places and GPX/KML import and export.\n\n'
          'For simulator or device testing with Xcode: export a GPX from the route simulator, add it to your project, then use Debug > Simulate Location (or set it as the scheme\'s default location).',
          style: context.tt.bodyMedium,
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(onPressed: () => Get.toNamed(PageNames.locSaved), icon: const Icon(Icons.ios_share_rounded), label: const Text('Saved routes & GPX export')),
      ];
}
