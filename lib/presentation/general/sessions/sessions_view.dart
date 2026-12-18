import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/service/getx_service/session_manager.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';

/// Active Sessions state: a one-second tick for elapsed times and the Stop All busy flag.
class SessionsController extends GetxController {
  Timer? _tick;

  /// Bumped every second so elapsed times redraw.
  final tick = 0.obs;
  final busy = false.obs;

  @override
  void onInit() {
    super.onInit();
    SessionManager.to.reconcileAll();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => tick.value++);
  }

  @override
  void onClose() {
    _tick?.cancel();
    super.onClose();
  }

  String fmt(Duration d) => '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  Future<void> stopAll() async {
    busy.value = true;
    final errors = await SessionManager.to.stopAll();
    busy.value = false;
    DfFeedback.toast(errors.isEmpty ? 'All DevFriend sessions stopped' : 'Some sessions reported cleanup errors: ${errors.join('; ')}', error: errors.isNotEmpty);
  }
}

class SessionsBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(SessionsController());
  }
}

/// APP-05 Active Sessions: confirmed native state, elapsed time, individual Stop and Stop All.
class SessionsView extends GetView<SessionsController> {
  const SessionsView({super.key});

  @override
  Widget build(BuildContext context) {
    final mgr = SessionManager.to;
    return Obx(() {
      controller.tick.value; // redraw elapsed times every second
      final sessions = mgr.active;
      return DfPage(
        title: 'Active sessions',
        subtitle: '${sessions.length} running',
        bottom: sessions.isEmpty
            ? null
            : DfPrimaryBar(children: [
                FilledButton.icon(
                  onPressed: controller.busy.value ? null : controller.stopAll,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('Stop all & restore normal'),
                ),
              ]),
        body: sessions.isEmpty
            ? const DfEmptyState(
                icon: Icons.bolt_outlined,
                title: 'Nothing is running',
                message: 'Network simulation, mock location and the floating inspector appear here while active. Opening a tool never starts a session automatically.',
              )
            : Column(
                children: [
                  for (final s in sessions)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: DfCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Expanded(child: Text(s.title, style: Theme.of(context).textTheme.titleMedium)),
                              DfStatusChip(
                                switch (s.state) {
                                  SessionState.running => 'Running',
                                  SessionState.paused => 'Paused',
                                  SessionState.starting => 'Starting',
                                  SessionState.stopping => 'Stopping',
                                  SessionState.interrupted => 'Interrupted',
                                },
                                tone: s.state == SessionState.interrupted ? DfTone.error : DfTone.info,
                              ),
                            ]),
                            const SizedBox(height: 6),
                            Text(s.summary),
                            const SizedBox(height: 4),
                            Text('Elapsed ${controller.fmt(s.elapsed)}', style: Theme.of(context).textTheme.bodySmall),
                            if (s.error != null) ...[const SizedBox(height: 8), DfBanner(s.error!, tone: DfTone.error)],
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: () async {
                                final err = await mgr.stop(s.type);
                                if (err != null) DfFeedback.toast('Stop reported an error: $err', error: true);
                              },
                              icon: const Icon(Icons.stop_rounded),
                              label: const Text('Stop'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  const DfBanner(
                    'Stop All only affects DevFriend-owned VPN, mock location, capture and overlays. Settings you changed manually (e.g. developer options) are not reverted automatically.',
                  ),
                ],
              ),
      );
    });
  }
}
