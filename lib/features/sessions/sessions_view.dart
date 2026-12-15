import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../core/sessions/session_manager.dart';
import '../../core/widgets/df_components.dart';
import '../../core/widgets/df_io.dart';
import '../../core/widgets/df_page.dart';

/// APP-05 Active Sessions: confirmed native state, elapsed time, individual Stop and Stop All.
class SessionsView extends StatefulWidget {
  const SessionsView({super.key});

  @override
  State<SessionsView> createState() => _SessionsViewState();
}

class _SessionsViewState extends State<SessionsView> {
  Timer? _tick;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    SessionManager.to.reconcileAll();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String _fmt(Duration d) => '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  Future<void> _stopAll() async {
    setState(() => _busy = true);
    final errors = await SessionManager.to.stopAll();
    setState(() => _busy = false);
    DfFeedback.toast(errors.isEmpty ? 'All DevFriend sessions stopped' : 'Some sessions reported cleanup errors: ${errors.join('; ')}', error: errors.isNotEmpty);
  }

  @override
  Widget build(BuildContext context) {
    final mgr = SessionManager.to;
    return Obx(() {
      final sessions = mgr.active;
      return DfPage(
        title: 'Active sessions',
        subtitle: '${sessions.length} running',
        bottom: sessions.isEmpty
            ? null
            : DfPrimaryBar(children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _stopAll,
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
                            Text('Elapsed ${_fmt(s.elapsed)}', style: Theme.of(context).textTheme.bodySmall),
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
