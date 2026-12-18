import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import 'kit_widgets.dart';

/// A decoded code, independent of the scanner source.
class ScannedCode {
  const ScannedCode({required this.value, required this.format, required this.source, this.type});
  final String value;
  final String format;
  final String source; // "Camera" or "Image"
  final String? type;

  /// Only web links are offered for opening, and only after an explicit tap + confirmation.
  Uri? get webUrl {
    final u = Uri.tryParse(value.trim());
    if (u == null || !(u.scheme == 'http' || u.scheme == 'https') || u.host.isEmpty) return null;
    return u;
  }

  static String formatLabel(BarcodeFormat f) => switch (f) {
        BarcodeFormat.qrCode => 'QR code',
        BarcodeFormat.ean13 => 'EAN-13',
        BarcodeFormat.ean8 => 'EAN-8',
        BarcodeFormat.upcA => 'UPC-A',
        BarcodeFormat.upcE => 'UPC-E',
        BarcodeFormat.code128 => 'Code 128',
        BarcodeFormat.code39 => 'Code 39',
        BarcodeFormat.code93 => 'Code 93',
        BarcodeFormat.dataMatrix => 'Data Matrix',
        BarcodeFormat.pdf417 => 'PDF417',
        BarcodeFormat.aztec => 'Aztec',
        _ => f.name,
      };

  static ScannedCode? from(Barcode b, String source) {
    final v = b.rawValue ?? b.displayValue;
    if (v == null) return null;
    return ScannedCode(value: v, format: formatLabel(b.format), source: source, type: b.type == BarcodeType.unknown ? null : b.type.name);
  }
}

class ScanTools {
  ScanTools._();

  /// Decodes a code from a user-picked image (mobile_scanner analyzeImage). Returns null when the user
  /// cancels; throws a readable [String] when nothing is found or the platform cannot analyze images.
  static Future<ScannedCode?> fromImage(List<BarcodeFormat> formats) async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image);
    final path = r?.files.single.path;
    if (path == null) return null;
    final ctrl = MobileScannerController(autoStart: false, formats: formats);
    try {
      final capture = await ctrl.analyzeImage(path, formats: formats);
      final codes = capture?.barcodes ?? const [];
      for (final b in codes) {
        final s = ScannedCode.from(b, 'Image');
        if (s != null) return s;
      }
      throw 'No supported code was found in this image. Try a sharper, well-lit image with the whole code visible.';
    } on MobileScannerException catch (e) {
      Logger.logs('ScanTools.fromImage: $e');
      throw e.errorCode == MobileScannerErrorCode.unsupported ? 'Scanning images is not supported on this device.' : 'The image could not be analyzed.';
    } finally {
      await ctrl.dispose();
    }
  }

  static Future<void> confirmAndOpen(Uri url) async {
    final ok = await DfFeedback.confirm('Open this link?', '${url.toString()}\n\nIt opens in your browser. Only continue if you trust where this code came from.', confirm: 'Open link');
    if (!ok) return;
    try {
      final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!opened) DfFeedback.toast('No app can open this link.', error: true);
    } catch (e) {
      Logger.logs('ScanTools.open: $e');
      DfFeedback.toast('The link could not be opened.', error: true);
    }
  }
}

/// Live camera scanner (mobile_scanner). Stops after the first detection. Permission denial and
/// unsupported devices get an honest state with a next step, never a fake preview.
class KitCameraScanner extends StatelessWidget {
  const KitCameraScanner({super.key, required this.formats, required this.onDetected, required this.onClose});
  final List<BarcodeFormat> formats;
  final ValueChanged<ScannedCode> onDetected;
  final VoidCallback onClose;

  Widget _error(BuildContext context, MobileScannerException e) {
    final (title, msg, action, onAction) = switch (e.errorCode) {
      MobileScannerErrorCode.permissionDenied => (
          'Camera permission denied',
          'DevFriend needs the camera only while this scanner is open. You can still scan from an image.',
          'Open settings',
          () => openAppSettings()
        ),
      MobileScannerErrorCode.unsupported => ('Not supported', 'Camera scanning is not supported on this device. Scan from an image instead.', null, null),
      _ => ('Camera unavailable', 'The camera could not be started (${e.errorDetails?.message ?? e.errorCode.name}). It may be in use by another app.', null, null),
    };
    return ColoredBox(
      color: context.df.surface,
      child: Center(child: SingleChildScrollView(child: DfEmptyState(icon: Icons.no_photography_outlined, title: title, message: msg, action: action, onAction: onAction))),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<KitCameraScannerController>(
      create: () => KitCameraScannerController(formats),
      builder: (c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(DfTokens.rMedium),
            child: SizedBox(
              height: 300,
              child: MobileScanner(
                controller: c.scanner,
                onDetect: (capture) => c.detect(capture, onDetected),
                errorBuilder: _error,
                placeholderBuilder: (_) => const Center(child: CircularProgressIndicator(semanticsLabel: 'Starting camera')),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(onPressed: onClose, icon: const Icon(Icons.stop_rounded), label: const Text('Stop camera')),
            ValueListenableBuilder(
              valueListenable: c.scanner,
              builder: (context, state, _) => state.torchState == TorchState.unavailable
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: state.torchState == TorchState.on ? 'Turn torch off' : 'Turn torch on',
                      icon: Icon(state.torchState == TorchState.on ? Icons.flash_on_rounded : Icons.flash_off_rounded),
                      onPressed: c.scanner.toggleTorch,
                    ),
            ),
          ]),
        ],
      ),
    );
  }
}

/// Local state of one [KitCameraScanner]: the scanner controller and whether a code was reported.
class KitCameraScannerController extends GetxController {
  KitCameraScannerController(this._formats);
  final List<BarcodeFormat> _formats;
  late final MobileScannerController scanner;
  bool _done = false;

  @override
  void onInit() {
    super.onInit();
    scanner = MobileScannerController(formats: _formats, detectionSpeed: DetectionSpeed.noDuplicates);
  }

  /// Reports the first decodable code once; later detections are ignored.
  void detect(BarcodeCapture capture, ValueChanged<ScannedCode> onDetected) {
    if (_done) return;
    for (final b in capture.barcodes) {
      final s = ScannedCode.from(b, 'Camera');
      if (s != null) {
        _done = true;
        onDetected(s);
        return;
      }
    }
  }

  @override
  void onClose() {
    scanner.dispose();
    super.onClose();
  }
}

/// Shows a decoded value. Links are never opened automatically; payments/other schemes are shown
/// as text only.
class ScannedResultCard extends StatelessWidget {
  const ScannedResultCard({super.key, required this.code, required this.onReset, this.extra = const []});
  final ScannedCode code;
  final VoidCallback onReset;
  final List<Widget> extra;

  @override
  Widget build(BuildContext context) {
    final url = code.webUrl;
    final scheme = Uri.tryParse(code.value.trim())?.scheme ?? '';
    return KitResultCard(
      title: 'Decoded ${code.format}',
      status: code.source,
      statusTone: DfTone.info,
      onCopy: () => DfFeedback.copy(code.value, what: 'Decoded text'),
      onShare: () => DfFeedback.shareText(code.value),
      onReset: onReset,
      extraActions: [if (url != null) FilledButton.tonalIcon(onPressed: () => ScanTools.confirmAndOpen(url), icon: const Icon(Icons.open_in_new_rounded, size: 18), label: const Text('Open link'))],
      children: [
        KitOutputText(code.value),
        if (code.type != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Content type: ${code.type}', style: context.tt.bodySmall)),
        if (url != null) ...[
          const SizedBox(height: 8),
          DfBanner('Link to ${url.host}. It is not opened automatically; check the address before opening it.', tone: DfTone.warning),
        ] else if (scheme.isNotEmpty && scheme != 'http' && scheme != 'https' && code.value.contains(':') && !code.value.contains(' ')) ...[
          const SizedBox(height: 8),
          DfBanner('This "$scheme:" content is shown as text only. DevFriend never runs payment, phone, Wi-Fi or other actions from scanned codes.', tone: DfTone.info),
        ],
        ...extra,
      ],
    );
  }
}
