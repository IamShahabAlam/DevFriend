import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../domain/dev_toolkit/jwt_tools.dart';
import 'kit_widgets.dart';

/// KIT-06 JWT inspector: decodes header and claims and explains exp/nbf/iat. It never verifies the
/// signature and never implies authorization. Tokens are not persisted.
class JwtController extends GetxController {
  final token = TextEditingController();
  final decoded = Rxn<JwtDecoded>();
  final error = RxnString();
  final decodedAt = Rxn<DateTime>();

  /// Fictional HS256 token (sub "demo-user", exp in 2020: shows the "expired" state).
  static const example = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.'
      'eyJzdWIiOiJkZW1vLXVzZXIiLCJuYW1lIjoiQWRhIEV4YW1wbGUiLCJyb2xlIjoidGVzdGVyIiwiaWF0IjoxNTc3ODM2ODAwLCJleHAiOjE1Nzc4NDA0MDB9.'
      'c2lnbmF0dXJlLW5vdC12ZXJpZmllZA';

  void loadExample() {
    token.text = example;
    decoded.value = null;
    error.value = null;
  }

  void run() {
    decoded.value = null;
    error.value = null;
    try {
      final now = DateTime.now().toUtc();
      decoded.value = JwtTools.decode(token.text, now: now);
      decodedAt.value = now;
    } on JwtError catch (e) {
      error.value = e.message;
    }
  }

  void reset() {
    token.clear();
    decoded.value = null;
    error.value = null;
  }

  @override
  void onClose() {
    token.dispose();
    super.onClose();
  }
}

class JwtBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(JwtController.new);
}

class JwtView extends GetView<JwtController> {
  const JwtView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'JWT inspector',
      toolId: 'kit.jwt',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        FilledButton(onPressed: c.run, child: const Text('Decode JWT')),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.key_rounded, text: 'Decode a JSON Web Token to read its header and claims.'),
          const DfBanner('Decode only. The signature is not verified, so a decoded token proves nothing about who issued it and does not authorize access.', tone: DfTone.warning, title: 'Not a verification'),
          const SizedBox(height: 12),
          DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DfTextArea(controller: c.token, label: 'JWT (a "Bearer " prefix is fine)', minLines: 3, maxLines: 8),
                KitExampleButton(onPressed: c.loadExample),
                Text('Tokens stay in memory and are not saved.', style: context.tt.bodySmall),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.error.value != null) return KitError(c.error.value!, title: 'Cannot decode');
            final d = c.decoded.value;
            if (d == null) return const KitResultPlaceholder(message: 'Paste a token and tap Decode JWT.');
            final now = c.decodedAt.value ?? DateTime.now().toUtc();
            final (statusText, tone) = d.kind == JwtKind.jwe
                ? ('Encrypted (JWE)', DfTone.neutral)
                : d.expired
                    ? ('Expired', DfTone.error)
                    : d.notYetValid
                        ? ('Not yet valid', DfTone.warning)
                        : d.timeClaims.any((t) => t.name == 'exp')
                            ? ('Within validity window', DfTone.success)
                            : ('No expiry claim', DfTone.neutral);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final w in d.warnings) ...[DfBanner(w, tone: DfTone.warning), const SizedBox(height: 8)],
                KitResultCard(
                  title: d.kind == JwtKind.jwe ? 'JWE protected header' : 'Decoded token',
                  status: statusText,
                  statusTone: tone,
                  onReset: c.reset,
                  children: [
                    if (d.kind == JwtKind.jws) ...[
                      DfKeyValue('Algorithm', d.algorithm ?? '(none)', copyable: false),
                      DfKeyValue('Signature', d.signatureLength == 0 ? 'empty' : '${d.signatureLength} bytes, not verified', copyable: false),
                    ],
                    for (final t in d.timeClaims)
                      DfKeyValue(
                        '${t.label} (${t.name})',
                        t.time == null ? '${t.raw} (invalid)' : '${t.time!.toIso8601String()}\n${Format.dateTime(t.time!)} local · ${JwtTools.relative(t.time!, now)}',
                        source: '${t.raw}',
                      ),
                    if (d.status.contains(ClaimTimeStatus.issuedInFuture)) const DfBanner('"iat" is in the future: the issuer\'s clock may be wrong.', tone: DfTone.warning),
                    const SizedBox(height: 8),
                    Text('Header', style: context.tt.titleSmall),
                    const SizedBox(height: 4),
                    DfCodeBlock(d.headerJson, copyLabel: 'header'),
                    if (d.payloadJson != null || d.payloadText != null) ...[
                      const SizedBox(height: 12),
                      Text('Payload (claims)', style: context.tt.titleSmall),
                      const SizedBox(height: 4),
                      DfCodeBlock(d.payloadJson ?? d.payloadText!, copyLabel: 'payload'),
                    ],
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, children: [
                      if (d.payloadJson != null) OutlinedButton.icon(onPressed: () => DfFeedback.copy(d.payloadJson!, what: 'Claims'), icon: const Icon(Icons.copy_rounded, size: 18), label: const Text('Copy claims')),
                    ]),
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
