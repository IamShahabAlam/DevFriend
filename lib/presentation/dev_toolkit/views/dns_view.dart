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

/// KIT-13 DNS lookup. A/AAAA through the operating-system resolver (addresses only, no TTL), or any
/// supported type through a DNS resolver the user explicitly chooses (RFC 1035 over UDP, TCP when the
/// answer is truncated). No system DNS introspection is faked. Record type and resolver persist.
class DnsController extends GetxController {
  static const tool = 'dns';

  /// Public resolvers offered as shortcuts. They are external services: the UI names the operator.
  static const presets = [('1.1.1.1', 'Cloudflare'), ('8.8.8.8', 'Google Public DNS'), ('9.9.9.9', 'Quad9')];

  final name = TextEditingController();
  final resolverIp = TextEditingController();
  final type = DnsType.a.obs;
  final useSystem = true.obs;
  final running = false.obs;
  final answer = Rxn<DnsAnswer>();
  final failure = Rxn<NetError>();
  final error = RxnString();
  final queried = ''.obs;
  NetCancelToken? _token;

  @override
  void onInit() {
    super.onInit();
    _load();
  }

  Future<void> _load() async {
    final t = await KitPrefs.get<String>(tool, 'type', DnsType.a.name);
    type.value = DnsType.values.firstWhere((e) => e.name == t, orElse: () => DnsType.a);
    useSystem.value = await KitPrefs.get<bool>(tool, 'useSystem', true);
    resolverIp.text = await KitPrefs.get<String>(tool, 'resolver', '');
  }

  bool get systemSupportsType => type.value == DnsType.a || type.value == DnsType.aaaa;

  void setType(DnsType t) {
    type.value = t;
    KitPrefs.set(tool, 'type', t.name);
  }

  void setUseSystem(bool v) {
    useSystem.value = v;
    KitPrefs.set(tool, 'useSystem', v);
  }

  void usePreset(String ip) {
    resolverIp.text = ip;
    setUseSystem(false);
  }

  void loadExample() {
    name.text = 'example.com';
    setType(DnsType.mx);
    answer.value = null;
    failure.value = null;
    error.value = null;
  }

  Future<void> run() async {
    answer.value = null;
    failure.value = null;
    error.value = null;
    final n = name.text.trim().replaceFirst(RegExp(r'^https?://'), '').split('/').first;
    final he = NetValidation.hostError(n);
    if (he != null) {
      error.value = he;
      return;
    }
    if (useSystem.value && !systemSupportsType) {
      error.value = 'The system resolver only returns A and AAAA addresses. Choose a resolver to query ${type.value.label} records.';
      return;
    }
    final ip = resolverIp.text.trim();
    if (!useSystem.value && NetValidation.parse(ip)?.isIp != true) {
      error.value = 'Enter the resolver as an IP address (for example a preset below or your network\'s DNS server).';
      return;
    }
    if (await KitNet.offline()) {
      failure.value = const NetError(NetFailure.unreachable, KitNet.offlineMessage);
      return;
    }
    if (!useSystem.value) KitPrefs.set(tool, 'resolver', ip);
    queried.value = '$n ${type.value.label}';
    final token = NetCancelToken();
    _token = token;
    running.value = true;
    try {
      final r = useSystem.value ? await DnsWire.system(n, type.value) : await DnsWire.query(ip, n, type.value, cancel: token);
      if (!token.isCancelled) answer.value = r;
    } on NetError catch (e) {
      if (!token.isCancelled) failure.value = e;
    } on FormatException catch (e) {
      if (!token.isCancelled) failure.value = NetError(NetFailure.protocol, 'The resolver sent an invalid answer (${e.message}).');
    } catch (e) {
      Logger.logs('DnsController.run: $e');
      if (!token.isCancelled) failure.value = NetError.classify(e, stage: 'DNS query');
    } finally {
      if (identical(_token, token)) {
        _token = null;
        running.value = false;
      }
    }
  }

  /// Stops the lookup immediately: the UDP/TCP socket is closed and a late answer is ignored. (The
  /// operating-system resolver call cannot be aborted; its result is discarded.)
  void cancel() {
    final t = _token;
    if (t == null) return;
    t.cancel();
    _token = null;
    running.value = false;
    answer.value = null;
    failure.value = const NetError(NetFailure.cancelled, 'The lookup was cancelled.');
  }

  void reset() {
    cancel();
    name.clear();
    answer.value = null;
    failure.value = null;
    error.value = null;
  }

  @override
  void onClose() {
    _token?.cancel();
    name.dispose();
    resolverIp.dispose();
    super.onClose();
  }
}

class DnsBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(DnsController.new);
}

class DnsView extends GetView<DnsController> {
  const DnsView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'DNS lookup',
      toolId: 'kit.dns',
      bottom: DfPrimaryBar(children: [
        Obx(() => c.running.value ? OutlinedButton(onPressed: c.cancel, child: const Text('Cancel')) : OutlinedButton(onPressed: c.reset, child: const Text('Reset'))),
        Obx(() => FilledButton(onPressed: c.running.value ? null : c.run, child: Text(c.running.value ? 'Looking up…' : 'Look up'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.dns_rounded, text: 'Resolve a domain name and see the records a resolver returns.'),
          Obx(() => KitNetworkNotice(
                message: c.useSystem.value
                    ? 'The lookup goes through this device\'s normal DNS settings (your network or Private DNS provider).'
                    : 'The query is sent directly to the resolver IP you enter${DnsController.presets.any((p) => p.$1 == c.resolverIp.text.trim()) ? ' (${DnsController.presets.firstWhere((p) => p.$1 == c.resolverIp.text.trim()).$2}, an external service)' : ''}, which sees the name you look up.',
              )),
          const SizedBox(height: 12),
          DfCard(
            child: Obx(() => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    KitField(label: 'Domain', child: TextField(controller: c.name, keyboardType: TextInputType.url, autocorrect: false, decoration: const InputDecoration(hintText: 'example.com'))),
                    KitField(label: 'Record type', child: KitChoice<DnsType>(values: DnsType.values, selected: c.type.value, label: (t) => t.label, onSelected: c.setType)),
                    KitField(
                      label: 'Resolver',
                      help: c.useSystem.value ? 'System resolver: A and AAAA only, without TTL (the operating system does not expose it).' : 'Direct query over UDP port 53, with TCP if the answer is truncated.',
                      child: KitChoice<bool>(values: const [true, false], selected: c.useSystem.value, label: (v) => v ? 'System resolver' : 'Choose a resolver', onSelected: c.setUseSystem),
                    ),
                    if (!c.useSystem.value) ...[
                      KitField(label: 'Resolver IP address', child: TextField(controller: c.resolverIp, keyboardType: TextInputType.number, decoration: const InputDecoration(hintText: 'e.g. 192.168.1.1'))),
                      Text('External public resolvers:', style: context.tt.bodySmall),
                      const SizedBox(height: 6),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        for (final (ip, who) in DnsController.presets) ActionChip(label: Text('$ip · $who'), onPressed: () => c.usePreset(ip)),
                      ]),
                      const SizedBox(height: 8),
                    ],
                    KitExampleButton(onPressed: c.loadExample),
                  ],
                )),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.running.value) return KitProgress(label: 'Querying ${c.queried.value}…', onCancel: c.cancel);
            if (c.error.value != null) return KitError(c.error.value!, title: 'Check the input');
            if (c.failure.value != null) return NetFailureBanner(c.failure.value!, onRetry: c.run);
            final a = c.answer.value;
            if (a == null) return const KitResultPlaceholder(message: 'Enter a domain and tap Look up.');
            final text = [
              'Query: ${c.queried.value} via ${a.resolver} (${a.transport})',
              'Status: ${a.rcodeLabel}, ${a.elapsed.inMilliseconds} ms',
              for (final r in a.records) '${r.name}\t${r.ttl ?? '-'}\t${r.typeLabel}\t${r.data}',
            ].join('\n');
            return KitResultCard(
              title: a.records.isEmpty ? 'No records' : '${a.records.length} ${a.records.length == 1 ? 'record' : 'records'}',
              status: a.rcode == 0 ? 'NOERROR' : a.rcodeLabel.split(' ').first,
              statusTone: a.rcode == 0 ? (a.records.isEmpty ? DfTone.warning : DfTone.success) : DfTone.error,
              onCopy: () => DfFeedback.copy(text, what: 'DNS answer'),
              onShare: () => DfFeedback.shareText(text),
              onReset: c.reset,
              children: [
                DfKeyValue('Resolver', a.resolver, copyable: false),
                DfKeyValue('Transport', a.transport, copyable: false),
                DfKeyValue('Response', '${a.rcodeLabel} · ${a.elapsed.inMilliseconds} ms', copyable: false),
                if (a.rcode == 0 && a.records.isEmpty) const DfBanner('The name exists but has no records of this type.', tone: DfTone.warning),
                for (final r in a.records) DfKeyValue('${r.typeLabel}${r.ttl == null ? '' : ' · TTL ${r.ttl} s'}', r.data, source: r.name, mono: true),
                if (!a.ttlAvailable) Padding(padding: const EdgeInsets.only(top: 8), child: Text('TTL: not available from the system resolver.', style: context.tt.bodySmall)),
              ],
            );
          }),
        ],
      ),
    );
  }
}
