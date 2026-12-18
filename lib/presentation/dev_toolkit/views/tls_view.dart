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

/// KIT-14 SSL/TLS certificate checker. Performs a normally validated handshake; an invalid certificate
/// is never accepted (it is only captured to explain the failure). Only display options persist.
class TlsController extends GetxController {
  static const tool = 'tls';

  final host = TextEditingController();
  final port = TextEditingController(text: '443');
  final showFingerprint = false.obs;
  final running = false.obs;
  final report = Rxn<TlsReport>();
  final error = RxnString();
  final checkedAt = Rxn<DateTime>();
  NetCancelToken? _token;

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<bool>(tool, 'showFingerprint', false).then((v) => showFingerprint.value = v);
  }

  void setShowFingerprint(bool v) {
    showFingerprint.value = v;
    KitPrefs.set(tool, 'showFingerprint', v);
  }

  void loadExample() {
    host.text = 'example.com';
    port.text = '443';
    report.value = null;
    error.value = null;
  }

  Future<void> run() async {
    report.value = null;
    error.value = null;
    final parsed = NetValidation.parse(host.text, defaultPort: int.tryParse(port.text.trim()));
    if (parsed == null) {
      error.value = NetValidation.hostError(host.text) ?? 'Enter a single host name.';
      return;
    }
    final pe = NetValidation.portError('${parsed.port ?? port.text}');
    if (pe != null) {
      error.value = pe;
      return;
    }
    if (await KitNet.offline()) {
      report.value = TlsReport(host: parsed.host, port: parsed.port!, trusted: false, failure: const NetError(NetFailure.unreachable, KitNet.offlineMessage));
      return;
    }
    final token = NetCancelToken();
    _token = token;
    running.value = true;
    try {
      final r = await TlsChecker.check(parsed.host, parsed.port!, cancel: token);
      if (!token.isCancelled) {
        report.value = r;
        checkedAt.value = DateTime.now().toUtc();
      }
    } catch (e) {
      Logger.logs('TlsController.run: $e');
      if (!token.isCancelled) error.value = 'The check could not run.';
    } finally {
      if (identical(_token, token)) {
        _token = null;
        running.value = false;
      }
    }
  }

  /// Closes the connection in flight; the UI returns to idle immediately.
  void cancel() {
    final t = _token;
    if (t == null) return;
    t.cancel();
    _token = null;
    running.value = false;
    report.value = TlsReport(host: host.text.trim(), port: int.tryParse(port.text.trim()) ?? 443, trusted: false, failure: const NetError(NetFailure.cancelled, 'The check was cancelled.'));
  }

  void reset() {
    cancel();
    host.clear();
    port.text = '443';
    report.value = null;
    error.value = null;
  }

  @override
  void onClose() {
    _token?.cancel();
    host.dispose();
    port.dispose();
    super.onClose();
  }
}

class TlsBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(TlsController.new);
}

class TlsView extends GetView<TlsController> {
  const TlsView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'SSL/TLS certificate checker',
      toolId: 'kit.tls',
      bottom: DfPrimaryBar(children: [
        Obx(() => c.running.value ? OutlinedButton(onPressed: c.cancel, child: const Text('Cancel')) : OutlinedButton(onPressed: c.reset, child: const Text('Reset'))),
        Obx(() => FilledButton(onPressed: c.running.value ? null : c.run, child: Text(c.running.value ? 'Checking…' : 'Check certificate'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.verified_user_rounded, text: 'Run a real TLS handshake and show the certificate, its validity and whether this device trusts it.'),
          const KitNetworkNotice(message: 'The check opens one TLS connection from this device to the host and port you enter. No data is sent after the handshake.'),
          const SizedBox(height: 12),
          DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KitField(label: 'Host name', child: TextField(controller: c.host, keyboardType: TextInputType.url, autocorrect: false, decoration: const InputDecoration(hintText: 'example.com'))),
                KitField(label: 'Port', child: TextField(controller: c.port, keyboardType: TextInputType.number)),
                Obx(() => KitSwitch(title: 'Show SHA-1 fingerprint', value: c.showFingerprint.value, onChanged: c.setShowFingerprint)),
                KitExampleButton(onPressed: c.loadExample),
                Text('example.com is a reserved documentation domain (IANA). It is contacted only when you tap Check certificate.', style: context.tt.bodySmall),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.running.value) return KitProgress(label: 'Resolving, connecting and handshaking…', onCancel: c.cancel);
            if (c.error.value != null) return KitError(c.error.value!, title: 'Check the input');
            final r = c.report.value;
            if (r == null) return const KitResultPlaceholder(message: 'Enter a host and tap Check certificate.');
            final now = c.checkedAt.value ?? DateTime.now().toUtc();
            final cert = r.cert;
            final diag = TlsChecker.diagnose(r, now);
            final lines = <(String, String)>[
              ('Host', '${r.host}:${r.port}${r.address == null ? '' : ' (${r.address})'}'),
              ('Trust', r.trusted ? 'Trusted: valid chain and host name' : 'Not trusted'),
              if (r.protocol != null) ('ALPN protocol', r.protocol!),
              if (cert != null) ...[
                ('Subject', cert.subject),
                ('Issuer', cert.issuer),
                ('Valid from', cert.notBefore.toIso8601String()),
                ('Valid until', cert.notAfter.toIso8601String()),
                ('Days to expiry', cert.expired(now) ? 'Expired ${-cert.daysToExpiry(now)} days ago' : '${cert.daysToExpiry(now)} days'),
                if (c.showFingerprint.value) ('SHA-1 fingerprint', cert.sha1),
              ],
            ];
            final text = [for (final (k, v) in lines) '$k: $v', if (r.failure != null) 'Error: ${r.failure}', ...diag].join('\n');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (r.failure != null) ...[NetFailureBanner(r.failure!, onRetry: c.run), const SizedBox(height: 12)],
                if (r.trusted || cert != null)
                  KitResultCard(
                    title: r.trusted ? 'Certificate is valid' : 'Certificate rejected',
                    status: r.trusted
                        ? (cert != null && cert.daysToExpiry(now) < 30 ? 'Expires soon' : 'Trusted')
                        : 'Untrusted',
                    statusTone: r.trusted ? (cert != null && cert.daysToExpiry(now) < 30 ? DfTone.warning : DfTone.success) : DfTone.error,
                    onCopy: () => DfFeedback.copy(text, what: 'Certificate details'),
                    onShare: () => DfFeedback.shareText(text),
                    onReset: c.reset,
                    children: [
                      if (!r.trusted) ...[
                        const DfBanner('The connection was refused because the certificate failed validation. The details below were captured for diagnosis only; the certificate was not accepted.',
                            tone: DfTone.warning),
                        for (final d in diag) Padding(padding: const EdgeInsets.only(top: 6), child: Text('• $d')),
                        const SizedBox(height: 8),
                      ],
                      for (final (k, v) in lines) DfKeyValue(k, v, mono: k.contains('fingerprint'), copyable: k == 'Subject' || k == 'Issuer' || k.contains('fingerprint')),
                      if (r.trusted) Text('Subject alternative names and the full chain are not exposed by the platform TLS API, so only the leaf certificate is shown.', style: context.tt.bodySmall),
                    ],
                  )
                else if (r.failure?.kind == NetFailure.tls)
                  DfBanner(diag.join(' '), tone: DfTone.info, title: 'Available diagnostic'),
              ],
            );
          }),
        ],
      ),
    );
  }
}
