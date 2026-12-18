import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/service/service_handler/settings_store.dart';
import '../../../domain/platform/contracts/network_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/network_lab/bandwidth.dart';
import '../../../data/services/network_lab/network_lab_service.dart';
import '../../../data/services/network_lab/network_session_controller.dart';

class MonitorController extends GetxController {
  final svc = NetworkLabService.to;
  final session = NetworkSessionController.to;
  final refreshing = false.obs;

  @override
  void onInit() {
    super.onInit();
    _init();
  }

  Future<void> _init() async {
    try {
      await svc.ready();
      await svc.startConnectivity();
      await session.reconcile();
    } catch (e) {
      Logger.logs('Monitor init failed: $e');
    }
  }

  Future<void> refreshNow() async {
    refreshing.value = true;
    await svc.refreshConnection();
    refreshing.value = false;
  }

  Future<void> openSettings() async {
    final ok = await svc.openNetworkSettings();
    if (!ok) DfFeedback.toast('Could not open network settings here. Open them from the system Settings app.', error: true);
  }
}

class MonitorBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(MonitorController.new);
}

/// NET-11/12 Network monitor: transport, connection details, switching log, session counters, caps and rates.
class MonitorView extends GetView<MonitorController> {
  const MonitorView({super.key});

  static const _labels = <String, String>{
    'transport': 'Transport',
    'validated': 'Internet validated (OS)',
    'metered': 'Metered',
    'vpnActive': 'VPN active',
    'otherVpn': 'Another app\'s VPN',
    'interfaceName': 'Interface',
    'addresses': 'IP addresses',
    'dnsServers': 'DNS servers',
    'gateway': 'Gateway',
    'ssid': 'Wi-Fi network (SSID)',
    'linkDownKbps': 'Link down (OS estimate)',
    'linkUpKbps': 'Link up (OS estimate)',
    'signalDbm': 'Signal strength',
  };

  static String _value(String k, Object? v) {
    if (v == null) return 'Unavailable';
    if (v is bool) return v ? 'Yes' : 'No';
    if (v is List) return v.isEmpty ? 'None' : v.join('\n');
    if ((k == 'linkDownKbps' || k == 'linkUpKbps') && v is num) return Bandwidth.label(v.toInt());
    if (k == 'signalDbm' && v is num) return '$v dBm';
    return '$v';
  }

  @override
  Widget build(BuildContext context) {
    final svc = controller.svc;
    final s = controller.session;
    return DfPage(
      title: 'Network monitor',
      toolId: 'net.monitor',
      actions: [
        Obx(() => IconButton(
              tooltip: 'Refresh connection details',
              onPressed: controller.refreshing.value ? null : controller.refreshNow,
              icon: const Icon(Icons.refresh_rounded),
            )),
      ],
      bottom: DfPrimaryBar(children: [
        FilledButton.icon(onPressed: controller.openSettings, icon: const Icon(Icons.settings_ethernet_rounded), label: const Text('Open network settings')),
      ]),
      body: Obx(() {
        final fields = svc.info.value?.fields ?? const <String, dynamic>{};
        final e = s.event.value;
        final last = svc.lastMeasurement;
        final unit = SettingsStore.to.speedUnit.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DfCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Current transport', style: context.tt.labelMedium?.copyWith(color: context.df.textMuted)),
                  const SizedBox(height: 4),
                  Text(NetworkLabService.transportLabel(svc.transports), style: context.tt.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Text(
                    'Switch Wi-Fi or mobile data yourself in system settings; DevFriend observes the change and logs it below. It never toggles radios.',
                    style: context.tt.bodySmall,
                  ),
                ],
              ),
            ),
            const DfSectionHeader('Connection details'),
            if (fields.isEmpty)
              const DfEmptyState(
                icon: Icons.info_outline_rounded,
                title: 'Details not available',
                message: 'This platform did not report interface details (addresses, DNS, link estimates). Transport changes are still observed.',
              )
            else
              DfCard(
                child: Column(children: [
                  for (final k in [..._labels.keys.where(fields.containsKey), ...fields.keys.where((k) => !_labels.containsKey(k))])
                    DfKeyValue(_labels[k] ?? k, _value(k, fields[k]), mono: k == 'addresses' || k == 'dnsServers' || k == 'gateway'),
                  if (fields.containsKey('linkDownKbps') || fields.containsKey('linkUpKbps'))
                    Text('Link estimates come from the OS and are not measured throughput.', style: context.tt.bodySmall),
                ]),
              ),
            DfSectionHeader('Connection switches', action: svc.switchLog.isEmpty ? null : 'Clear', onAction: svc.switchLog.clear),
            if (svc.switchLog.isEmpty)
              const DfEmptyState(icon: Icons.swap_horiz_rounded, title: 'No changes observed', message: 'Changes between Wi-Fi, cellular and no connection are listed here while DevFriend is running.')
            else
              DfListGroup(children: [
                for (final sw in svc.switchLog)
                  DfTile(module: 'NET', icon: Icons.swap_horiz_rounded, title: '${sw.from} → ${sw.to}', subtitle: Format.dateTime(sw.at)),
              ]),
            const DfSectionHeader('Simulation'),
            DfCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!s.isActive && !s.isInterrupted)
                    Text('No simulation running. Configured caps and session counters appear here while one runs.', style: context.tt.bodyMedium)
                  else ...[
                    Text(s.isInterrupted ? 'Interrupted: ${s.interruptedReason.value}' : 'State: ${e.state.name}', style: context.tt.titleSmall),
                    const SizedBox(height: 8),
                    if (e.config != null)
                      DfKeyValue('Configured caps', e.config!.mode == NetworkMode.offline ? 'Offline (blocked)' : '↓ ${Bandwidth.label(e.config!.downKbps)} · ↑ ${Bandwidth.label(e.config!.upKbps)}', copyable: false),
                    DfKeyValue('Observed rates', '↓ ${_kbps(e.observedDownKbps)} · ↑ ${_kbps(e.observedUpKbps)}', copyable: false),
                    DfKeyValue('Received / sent', '${Format.bytes(e.bytesDown)} / ${Format.bytes(e.bytesUp)}', copyable: false),
                    DfKeyValue('Packets dropped', '${e.packetsDropped}', copyable: false),
                    Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => Get.toNamed(PageNames.netSession), child: const Text('Open session'))),
                  ],
                ],
              ),
            ),
            const DfSectionHeader('Last measured rates'),
            DfCard(
              child: last == null
                  ? Text('No speed test yet.', style: context.tt.bodyMedium)
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      DfKeyValue('Download', last.downBps == null ? '—' : Format.bitrate(last.downBps!, unit: unit), copyable: false),
                      DfKeyValue('Upload', last.upBps == null ? '—' : Format.bitrate(last.upBps!, unit: unit), copyable: false),
                      DfKeyValue('HTTPS latency', last.latencyMs == null ? '—' : '${last.latencyMs!.toStringAsFixed(0)} ms', copyable: false),
                      Text('${Format.dateTime(last.at)} · ${last.host}', style: context.tt.bodySmall),
                    ]),
            ),
            const SizedBox(height: DfTokens.s16),
          ],
        );
      }),
    );
  }

  static String _kbps(double? v) => v == null ? 'not reported' : (v.round() == 0 ? '0 Kbps' : Bandwidth.label(v.round()));
}
