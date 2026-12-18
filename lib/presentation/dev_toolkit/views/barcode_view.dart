import 'dart:isolate';
import 'dart:typed_data';

import 'package:barcode_widget/barcode_widget.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:mobile_scanner/mobile_scanner.dart' show BarcodeFormat;

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/barcode_tools.dart';
import 'kit_widgets.dart';
import 'scanner_widgets.dart';

/// KIT-03 barcode generator & validator: EAN-13, EAN-8, UPC-A, Code 128, Code 39. Validates length,
/// character set and check digit, generates and exports PNG, scans camera/images. A valid checksum
/// does not mean a genuine product. Only the last format persists.
class BarcodeController extends GetxController {
  static const tool = 'barcode';

  final value = TextEditingController();
  final format = CodeFormat.ean13.obs;
  final check = Rxn<BarcodeCheck>();
  final cameraOn = false.obs;
  final scanning = false.obs;
  final scanned = Rxn<ScannedCode>();
  final scanError = RxnString();
  final exporting = false.obs;

  static BarcodeFormat scannerFormat(CodeFormat f) => switch (f) {
        CodeFormat.ean13 => BarcodeFormat.ean13,
        CodeFormat.ean8 => BarcodeFormat.ean8,
        CodeFormat.upcA => BarcodeFormat.upcA,
        CodeFormat.code128 => BarcodeFormat.code128,
        CodeFormat.code39 => BarcodeFormat.code39,
      };

  static const scanFormats = [BarcodeFormat.ean13, BarcodeFormat.ean8, BarcodeFormat.upcA, BarcodeFormat.upcE, BarcodeFormat.code128, BarcodeFormat.code39];

  @override
  void onInit() {
    super.onInit();
    KitPrefs.get<String>(tool, 'format', CodeFormat.ean13.name).then((f) => format.value = CodeFormat.values.firstWhere((e) => e.name == f, orElse: () => CodeFormat.ean13));
  }

  void setFormat(CodeFormat f) {
    format.value = f;
    KitPrefs.set(tool, 'format', f.name);
    check.value = null;
  }

  static String exampleFor(CodeFormat f) => switch (f) {
        CodeFormat.ean13 => '5901234123457',
        CodeFormat.ean8 => '9638507',
        CodeFormat.upcA => '036000291452',
        CodeFormat.code128 => 'DF-2026/ITEM#42',
        CodeFormat.code39 => 'DEVFRIEND-042',
      };

  void loadExample() {
    value.text = exampleFor(format.value);
    check.value = null;
  }

  void validate() => check.value = BarcodeRules.validate(format.value, value.text);

  void useComputed() {
    final full = check.value?.computedFull;
    if (full == null) return;
    value.text = full;
    validate();
  }

  Future<Uint8List?> _png() async {
    final c = check.value;
    if (c == null || !c.valid) return null;
    exporting.value = true;
    final f = format.value;
    final data = c.normalized!;
    try {
      return await Isolate.run(() => CodeRenderer.barcodePng(f, data));
    } catch (e) {
      Logger.logs('BarcodeController._png: $e');
      DfFeedback.toast('The PNG could not be created.', error: true);
      return null;
    } finally {
      exporting.value = false;
    }
  }

  String get _fileName => 'devfriend-${format.value.name}.png';

  Future<void> savePng() async {
    final b = await _png();
    if (b != null) await KitFiles.saveCopy(b, _fileName, mime: 'image/png');
  }

  Future<void> sharePng() async {
    final b = await _png();
    if (b != null) await DfFeedback.shareBytes(b, _fileName, mime: 'image/png');
  }

  void startCamera() {
    scanned.value = null;
    scanError.value = null;
    cameraOn.value = true;
  }

  void onDetected(ScannedCode c) {
    cameraOn.value = false;
    scanned.value = c;
  }

  Future<void> scanImage() async {
    cameraOn.value = false;
    scanned.value = null;
    scanError.value = null;
    scanning.value = true;
    try {
      final r = await ScanTools.fromImage(scanFormats);
      if (r != null) scanned.value = r;
    } on String catch (m) {
      scanError.value = m;
    } catch (e) {
      Logger.logs('BarcodeController.scanImage: $e');
      scanError.value = 'The image could not be scanned.';
    } finally {
      scanning.value = false;
    }
  }

  /// Copies a scanned value into the validator with the matching format.
  void validateScanned() {
    final s = scanned.value;
    if (s == null) return;
    for (final f in CodeFormat.values) {
      if (f.label == s.format) setFormat(f);
    }
    value.text = s.value;
    validate();
  }

  void reset() {
    value.clear();
    check.value = null;
    scanned.value = null;
    scanError.value = null;
    cameraOn.value = false;
  }

  @override
  void onClose() {
    value.dispose();
    super.onClose();
  }
}

class BarcodeBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(BarcodeController.new);
}

class BarcodeView extends GetView<BarcodeController> {
  const BarcodeView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'Barcode generator & validator',
      toolId: 'kit.barcode',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        FilledButton(onPressed: c.validate, child: const Text('Validate & generate')),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.barcode_reader, text: 'Check length, characters and check digits, generate an image, or scan a barcode.'),
          DfCard(
            child: Obx(() => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    KitField(label: 'Format', child: KitChoice<CodeFormat>(values: CodeFormat.values, selected: c.format.value, label: (f) => f.label, onSelected: c.setFormat)),
                    KitField(
                      label: 'Barcode value',
                      help: c.format.value.numericWithCheckDigit
                          ? 'Enter all ${c.format.value.fullLength} digits, or ${c.format.value.fullLength! - 1} to compute the check digit.'
                          : c.format.value == CodeFormat.code39
                              ? 'Allowed: 0-9, A-Z, space and - . \$ / + %'
                              : 'ASCII text, up to ${BarcodeRules.maxLength} characters.',
                      child: TextField(
                        controller: c.value,
                        keyboardType: c.format.value.numericWithCheckDigit ? TextInputType.number : TextInputType.text,
                        decoration: InputDecoration(hintText: BarcodeController.exampleFor(c.format.value)),
                        onSubmitted: (_) => c.validate(),
                      ),
                    ),
                    KitExampleButton(onPressed: c.loadExample),
                  ],
                )),
          ),
          const SizedBox(height: 16),
          Obx(() {
            final r = c.check.value;
            if (r == null) return const KitResultPlaceholder(message: 'Enter a value and tap Validate & generate.');
            if (!r.valid) {
              return KitError(r.message, title: 'Not valid', action: r.computedFull != null ? 'Use ${r.computedFull}' : null, onAction: r.computedFull != null ? c.useComputed : null);
            }
            return KitResultCard(
              title: 'Valid ${c.format.value.label}',
              status: r.expectedCheckDigit != null ? 'Check digit ${r.expectedCheckDigit}' : 'Encodable',
              onCopy: () => DfFeedback.copy(r.normalized!, what: 'Value'),
              onShare: c.exporting.value ? null : c.sharePng,
              onSave: c.exporting.value ? null : c.savePng,
              onReset: c.reset,
              children: [
                Text(r.message),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(DfTokens.rMedium)), // codes are always black on white
                  child: Semantics(
                    label: '${c.format.value.label} barcode ${r.normalized}',
                    image: true,
                    child: BarcodeWidget(
                      barcode: c.format.value.barcode,
                      data: r.normalized!,
                      height: 110,
                      color: Colors.black,
                      backgroundColor: Colors.white,
                      style: const TextStyle(color: Colors.black, fontSize: 14),
                      errorBuilder: (context, e) => Text('Cannot draw: $e', style: const TextStyle(color: Colors.black)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const DfBanner('A correct check digit only proves the number is well-formed. It does not prove the product is genuine or registered.', tone: DfTone.info),
              ],
            );
          }),
          const DfSectionHeader('Scan a barcode'),
          Obx(() => DfCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (c.cameraOn.value)
                      KitCameraScanner(formats: BarcodeController.scanFormats, onDetected: c.onDetected, onClose: () => c.cameraOn.value = false)
                    else
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        FilledButton.tonalIcon(onPressed: c.startCamera, icon: const Icon(Icons.photo_camera_rounded), label: const Text('Scan with camera')),
                        OutlinedButton.icon(onPressed: c.scanning.value ? null : c.scanImage, icon: const Icon(Icons.image_rounded), label: const Text('Scan an image')),
                      ]),
                    const SizedBox(height: 8),
                    Text('Supports EAN-13, EAN-8, UPC-A/E, Code 128 and Code 39.', style: context.tt.bodySmall),
                  ],
                ),
              )),
          const SizedBox(height: 12),
          Obx(() {
            if (c.scanning.value) return const KitProgress(label: 'Reading the image…');
            if (c.scanError.value != null) return KitError(c.scanError.value!);
            final s = c.scanned.value;
            if (s == null) return const SizedBox.shrink();
            final validatable = CodeFormat.values.any((f) => f.label == s.format);
            return ScannedResultCard(
              code: s,
              onReset: () => c.scanned.value = null,
              extra: [if (validatable) Padding(padding: const EdgeInsets.only(top: 8), child: OutlinedButton(onPressed: c.validateScanned, child: const Text('Validate this value')))],
            );
          }),
        ],
      ),
    );
  }
}
