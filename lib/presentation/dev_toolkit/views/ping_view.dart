import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/net_tools.dart';
import 'kit_widgets.dart';
import 'net_common.dart';

/// KIT-12 connectivity / latency test. One user-entered host, 1–10 attempts one second apart, short
/// timeouts and Cancel. Each method is labelled for what it measures: TCP connect, HTTPS request, or
/// real ICMP through the system ping program (Android only, if the device allows it).
class PingController extends GetxController {
  static const tool = 'ping';

  final host = TextEditingController();
  final port = TextEditingController(text: '443');
  final method = PingMethod.tcp.obs;
  final attempts = 4.obs;
  final rememberHost = false.obs;
  final running = false.obs;
  final samples = <PingSample>[].obs;
  final error = RxnString();
  final fatal = Rxn<NetError>();
  final ranHost = ''.obs;
  NetCancelToken? _token;

  bool get icmpAvailable => Platform.isAndroid;

  @override
  void onInit() {
    super.onInit();
    _load();
  }

  Future<void> _load() async {
    final m = await KitPrefs.get<String>(tool, 'method', PingMethod.tcp.name);
    final pm = PingMethod.values.firstWhere((e) => e.name == m, orElse: () => PingMethod.tcp);
    method.value = pm == PingMethod.icmp && !icmpAvailable ? PingMethod.tcp : pm;
    attempts.value = (await KitPrefs.get<int>(tool, 'attempts', 4)).clamp(1, PingTools.maxAttempts);
    rememberHost.value = await KitPrefs.get<bool>(tool, 'rememberHost', false);
    if (rememberHost.value) host.text = await KitPrefs.get<String>(tool, 'host', '');
  }

  void setMethod(PingMethod m) {
    method.value = m;
    KitPrefs.set(tool, 'method', m.name);
    if (m == PingMethod.https && port.text.trim() != '443') port.text = '443';
  }

  void setAttempts(int n) {
    attempts.value = n;
    KitPrefs.set(tool, 'attempts', n);
  }

  void setRemember(bool v) {
    rememberHost.value = v;
    KitPrefs.set(tool, 'rememberHost', v);
    if (!v) KitPrefs.set(tool, 'host', null); // forget immediately
  }

  void loadExample() {
    host.text = 'example.com';
    port.text = '443';
    samples.clear();
    error.value = null;
    fatal.value = null;
  }

  Future<void> run() async {
    error.value = null;
    fatal.value = null;
    samples.clear();
    final parsed = NetValidation.parse(host.text);
    if (parsed == null) {
      error.value = NetValidation.hostError(host.text) ?? 'Enter a single host name or IP address.';
      return;
    }
    int? p;
    if (method.value != PingMethod.icmp) {
      final pe = NetValidation.portError(parsed.port?.toString() ?? port.text);
      if (pe != null) {
        error.value = pe;
        return;
      }
      p = parsed.port ?? int.parse(port.text.trim());
    }
    if (await KitNet.offline()) {
      fatal.value = const NetError(NetFailure.unreachable, KitNet.offlineMessage);
      return;
    }
    if (rememberHost.value) KitPrefs.set(tool, 'host', parsed.host);
    ranHost.value = p == null ? parsed.host : '${parsed.host}:$p';
    final token = NetCancelToken();
    _token = token;
    running.value = true;
    HttpClient? client;
    try {
      if (method.value == PingMethod.https) client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      for (var i = 1; i <= attempts.value; i++) {
        if (token.isCancelled) break;
        final s = switch (method.value) {
          PingMethod.tcp => await PingTools.tcp(parsed.host, p!, i, cancel: token),
          PingMethod.https => await PingTools.https(client!, parsed.host, p!, i, cancel: token),
          PingMethod.icmp => await PingTools.icmp(parsed.host, i, cancel: token),
        };
        if (token.isCancelled) break;
        samples.add(s);
        // A DNS failure or an unavailable method will not change on retry: stop early.
        if (s.error?.kind == NetFailure.dns || (method.value == PingMethod.icmp && s.error?.kind == NetFailure.other)) {
          fatal.value = s.error;
          break;
        }
        if (i < attempts.value) await _pause(token); // rate limit: one attempt per second
      }
    } catch (e) {
      Logger.logs('PingController.run: $e');
      fatal.value = NetError.classify(e);
    } finally {
      client?.close(force: true);
      if (identical(_token, token)) {
        running.value = false;
        _token = null;
      }
      if (token.isCancelled) fatal.value ??= const NetError(NetFailure.cancelled, 'Stopped before all attempts finished.');
    }
  }

  /// One-second gap between attempts that ends early on Cancel.
  static Future<void> _pause(NetCancelToken token) {
    final done = Completer<void>();
    final timer = Timer(const Duration(seconds: 1), () {
      if (!done.isCompleted) done.complete();
    });
    token.onCancel(() {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  void cancel() => _token?.cancel();

  void reset() {
    cancel();
    host.clear();
    samples.clear();
    error.value = null;
    fatal.value = null;
  }

  @override
  void onClose() {
    _token?.cancel();
    host.dispose();
    port.dispose();
    super.onClose();
  }
}

class PingBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(PingController.new);
}

class PingView extends GetView<PingController> {
  const PingView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final methods = [PingMethod.tcp, PingMethod.https, if (c.icmpAvailable) PingMethod.icmp];
    return DfPage(
      title: 'Connectivity / ping test',
      toolId: 'kit.ping',
      bottom: DfPrimaryBar(children: [
        Obx(() => c.running.value ? OutlinedButton(onPressed: c.cancel, child: const Text('Cancel')) : OutlinedButton(onPressed: c.reset, child: const Text('Reset'))),
        Obx(() => FilledButton(onPressed: c.running.value ? null : c.run, child: Text(c.running.value ? 'Testing…' : 'Run test'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.network_ping_rounded, text: 'Measure reachability and response time of one host you choose.'),
          const KitNetworkNotice(message: 'Running the test sends a few connections or packets from this device to the host you enter, one per second. Nothing runs in the background and no other hosts or ports are probed.'),
          const SizedBox(height: 12),
          DfCard(
            child: Obx(() => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    KitField(label: 'Host', child: TextField(controller: c.host, keyboardType: TextInputType.url, autocorrect: false, decoration: const InputDecoration(hintText: 'example.com or 192.0.2.10'))),
                    KitField(label: 'Method', help: c.method.value.explanation, child: KitChoice<PingMethod>(values: methods, selected: c.method.value, label: (m) => m.label, onSelected: c.setMethod)),
                    if (!c.icmpAvailable) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text('ICMP ping is not available on iOS apps, so TCP and HTTPS timing are offered instead.', style: context.tt.bodySmall)),
                    if (c.method.value != PingMethod.icmp)
                      KitField(label: 'Port', child: TextField(controller: c.port, keyboardType: TextInputType.number, decoration: const InputDecoration(hintText: '443'))),
                    KitField(label: 'Attempts', child: KitChoice<int>(values: const [1, 4, 10], selected: c.attempts.value, label: (n) => '$n', onSelected: c.setAttempts)),
                    KitSwitch(title: 'Remember the last host', subtitle: 'Off by default. Only the host name is kept.', value: c.rememberHost.value, onChanged: c.setRemember),
                    KitExampleButton(onPressed: c.loadExample),
                  ],
                )),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.error.value != null) return KitError(c.error.value!, title: 'Check the input');
            final samples = c.samples.toList();
            if (samples.isEmpty && c.fatal.value == null) {
              return c.running.value ? KitProgress(label: 'Contacting ${c.ranHost.value}…', onCancel: c.cancel) : const KitResultPlaceholder(message: 'Enter a host and tap Run test.');
            }
            final st = PingStats.of(samples);
            final text = [
              '${c.method.value.label} to ${c.ranHost.value}',
              for (final s in samples) '#${s.attempt}: ${s.ok ? '${s.ms!.toStringAsFixed(1)} ms ${s.detail ?? ''}' : s.error!.toString()}',
              'Sent ${st.sent}, received ${st.received}, loss ${st.lossPercent.toStringAsFixed(0)}%',
              if (st.avgMs != null) 'min/avg/max ${st.minMs!.toStringAsFixed(1)}/${st.avgMs!.toStringAsFixed(1)}/${st.maxMs!.toStringAsFixed(1)} ms',
            ].join('\n');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (c.fatal.value != null) ...[NetFailureBanner(c.fatal.value!, onRetry: c.running.value ? null : c.run), const SizedBox(height: 12)],
                if (samples.isNotEmpty)
                  KitResultCard(
                    title: c.method.value.label,
                    status: c.running.value ? 'Running' : '${st.received}/${st.sent} replies',
                    statusTone: st.received == 0 ? DfTone.error : (st.received < st.sent ? DfTone.warning : DfTone.success),
                    onCopy: c.running.value ? null : () => DfFeedback.copy(text, what: 'Results'),
                    onShare: c.running.value ? null : () => DfFeedback.shareText(text),
                    children: [
                      Text('Host: ${c.ranHost.value}', style: context.tt.bodySmall),
                      const SizedBox(height: 8),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        SizedBox(width: 130, child: DfStatTile(label: 'Average', value: st.avgMs?.toStringAsFixed(1) ?? '—', unit: 'ms')),
                        SizedBox(width: 130, child: DfStatTile(label: 'Min / max', value: st.minMs == null ? '—' : '${st.minMs!.toStringAsFixed(0)}/${st.maxMs!.toStringAsFixed(0)}', unit: 'ms')),
                        SizedBox(width: 130, child: DfStatTile(label: 'Loss', value: st.lossPercent.toStringAsFixed(0), unit: '%')),
                      ]),
                      const SizedBox(height: 8),
                      for (final s in samples)
                        DfKeyValue('Attempt ${s.attempt}', s.ok ? '${s.ms!.toStringAsFixed(1)} ms${s.detail == null ? '' : ' · ${s.detail}'}' : '${s.error!.kind.label}: ${s.error!.message}', copyable: false),
                      if (c.running.value) const LinearProgressIndicator(semanticsLabel: 'Test running'),
                    ],
                  ),
              ],
            );
          }),
        ],
      ),
    );
  }
}
