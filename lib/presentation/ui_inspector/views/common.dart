import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../data/repositories/ui_inspector/ui_store.dart';
import '../../../domain/ui_inspector/color_math.dart';
import '../../../domain/ui_inspector/image_codec.dart';

/// Picked image bytes (the original file is only read, never modified).
class PickedImage {
  PickedImage(this.bytes, this.name);
  final Uint8List bytes;
  final String name;
}

class ImageInput {
  ImageInput._();

  /// Opens the system picker for a PNG/JPEG. Returns null when cancelled. Any cached copy the picker
  /// made is deleted right after reading.
  static Future<PickedImage?> pick() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['png', 'jpg', 'jpeg'], withData: true);
    if (res == null || res.files.isEmpty) return null;
    final f = res.files.first;
    final bytes = f.bytes;
    unawaited(_clearPickerCache());
    if (bytes == null) throw ImageCodecException('The file could not be read.');
    return PickedImage(bytes, f.name);
  }

  static Future<void> _clearPickerCache() async {
    try {
      await FilePicker.platform.clearTemporaryFiles();
    } catch (e) {
      Logger.logs('clearTemporaryFiles: $e');
    }
  }

  /// Converts decoded RGBA to a GPU image for painting.
  static Future<ui.Image> toUiImage(int width, int height, Uint8List rgba) {
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(rgba, width, height, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  static String errorText(Object e) => e is ImageCodecException ? e.message : 'The image could not be opened.';
}

/// Swatch + HEX / RGB / HSL with individual copy (UI-03).
class ColorValueCard extends StatelessWidget {
  const ColorValueCard({super.key, required this.color, this.title, this.showAlpha = false, this.actions = const [], this.caption});
  final Rgb color;
  final String? title;
  final bool showAlpha;
  final List<Widget> actions;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final hex = showAlpha ? color.hexWithAlpha : color.hex;
    final rgb = showAlpha ? color.rgbaString : color.rgbString;
    return DfCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ColorSwatchBox(color: color, size: 52),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (title != null) Text(title!, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted)),
                    SelectableText(hex, style: AppTheme.mono(context, size: 18).copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          DfKeyValue('HEX', hex, mono: true),
          DfKeyValue('RGB', rgb, mono: true),
          DfKeyValue('HSL', color.hsl.display, mono: true),
          if (caption != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(caption!, style: context.tt.bodySmall?.copyWith(color: context.df.textMuted))),
          if (actions.isNotEmpty) ...[const SizedBox(height: 8), Wrap(spacing: 8, runSpacing: 8, children: actions)],
        ],
      ),
    );
  }
}

/// A colour sample with a border so white/black swatches stay visible in both themes.
class ColorSwatchBox extends StatelessWidget {
  const ColorSwatchBox({super.key, required this.color, this.size = 40, this.selected = false, this.onTap, this.onLongPress, this.label});
  final Rgb color;
  final double size;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final box = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Color(color.opaque.argb),
        borderRadius: BorderRadius.circular(DfTokens.rSmall),
        border: Border.all(color: selected ? context.cs.primary : context.df.border, width: selected ? 3 : 1),
      ),
    );
    if (onTap == null && onLongPress == null) return Semantics(label: label ?? color.hex, child: box);
    return Semantics(
      button: true,
      selected: selected,
      label: label ?? color.hex,
      child: Tooltip(
        message: label ?? color.hex,
        child: InkWell(borderRadius: BorderRadius.circular(DfTokens.rSmall), onTap: onTap, onLongPress: onLongPress, child: box),
      ),
    );
  }
}

/// Hex/RGB/HSL text input with inline validation and a live swatch.
class ColorField extends StatelessWidget {
  const ColorField({super.key, required this.label, required this.value, required this.onChanged});
  final String label;
  final Rgb value;
  final ValueChanged<Rgb> onChanged;

  @override
  Widget build(BuildContext context) {
    return DfLocal<ColorFieldController>(
      create: () => ColorFieldController(value.hex),
      didUpdate: (c) => c.sync(value),
      builder: (c) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 4), child: ColorSwatchBox(color: value, size: 48, label: '$label ${value.hex}')),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: c.text,
              style: AppTheme.mono(context, size: 15),
              autocorrect: false,
              decoration: InputDecoration(labelText: label, hintText: '#RRGGBB, rgb() or hsl()', errorText: c.error, errorMaxLines: 2),
              onChanged: (v) {
                final parsed = c.validate(v);
                if (parsed != null) onChanged(parsed);
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Local state of one [ColorField]: the text being typed and its validation error.
class ColorFieldController extends GetxController {
  ColorFieldController(this._initial);
  final String _initial;
  late final TextEditingController text;
  String? error;

  @override
  void onInit() {
    super.onInit();
    text = TextEditingController(text: _initial);
  }

  /// Shows [value] when the parent changes it to something other than what is typed.
  void sync(Rgb value) {
    if (ColorMath.parse(text.text)?.hex != value.hex) {
      text.text = value.hex;
      error = null;
    }
  }

  /// Validates [input] and returns the parsed colour, or null when it is not one.
  Rgb? validate(String input) {
    final c = ColorMath.parse(input);
    error = input.trim().isEmpty ? 'Enter a colour' : (c == null ? 'Not a valid colour' : null);
    update();
    return c;
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}

/// Status pill with the same look as [DfStatusChip], but its label wraps instead of overflowing
/// (320 px wide at 200% text). Text always carries the meaning; colour only supports it.
class InspectorChip extends StatelessWidget {
  const InspectorChip(this.label, {super.key, this.tone = DfTone.neutral, this.icon});
  final String label;
  final DfTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final df = context.df;
    final (fg, bg) = switch (tone) {
      DfTone.neutral => (df.textMuted, df.surfaceMuted),
      DfTone.info => (df.info, df.infoBg),
      DfTone.success => (df.success, df.successBg),
      DfTone.warning => (df.warning, df.warningBg),
      DfTone.error => (df.error, df.errorBg),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 14, color: fg), const SizedBox(width: 4)],
        Flexible(child: Text(label, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600))),
      ]),
    );
  }
}

/// Small copy chip used in compact panels.
class CopyChip extends StatelessWidget {
  const CopyChip({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: const Icon(Icons.copy_rounded, size: 16),
      label: Text('$label  $value', style: AppTheme.mono(context, size: 12)),
      tooltip: 'Copy $label',
      onPressed: () => DfFeedback.copy(value, what: label),
    );
  }
}

/// Asks for a name/palette and saves [c] to the palette (`ui_saved_assets`).
Future<void> saveColorToPalette(BuildContext context, Rgb c) async {
  final store = UiInspectorStore.to;
  final answer = await showDialog<(String, String)>(
    context: context,
    builder: (ctx) => DfLocal<_PaletteDialogController>(create: () => _PaletteDialogController(c.hex, store.paletteNames.isEmpty ? UiInspectorStore.defaultPalette : store.paletteNames.first), builder: (f) => AlertDialog(
      title: const Text('Save to palette'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: f.name, decoration: const InputDecoration(labelText: 'Colour name'), autofocus: true),
          const SizedBox(height: 12),
          TextField(controller: f.palette, decoration: const InputDecoration(labelText: 'Palette')),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, (f.name.text, f.palette.text)), child: const Text('Save')),
      ],
    )),
  );
  if (answer == null) return;
  final (n, p) = answer;
  try {
    final s = await store.saveToPalette(c.hex, name: n, palette: p);
    DfFeedback.toast('Saved "${s.name}" to ${s.palette}');
  } catch (e) {
    Logger.logs('saveColorToPalette: $e');
    DfFeedback.toast('Could not save the colour', error: true);
  }
}

/// Local state of the "Save to palette" dialog. Owns the text controllers until the dialog has closed.
class _PaletteDialogController extends GetxController {
  _PaletteDialogController(this._name, this._palette);
  final String _name;
  final String _palette;
  late final TextEditingController name;
  late final TextEditingController palette;

  @override
  void onInit() {
    super.onInit();
    name = TextEditingController(text: _name);
    palette = TextEditingController(text: _palette);
  }

  @override
  void onClose() {
    name.dispose();
    palette.dispose();
    super.onClose();
  }
}
