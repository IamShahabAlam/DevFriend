import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'df_local.dart';

/// Single text input dialog. Returns the trimmed text, or null when cancelled.
///
/// The text controller belongs to the dialog's own widget tree, so it is disposed only after the closing
/// animation. Disposing it right after `showDialog` returns breaks the dialog while it (and the keyboard) is
/// still closing. An empty answer shows an error instead of silently doing nothing (unless [allowEmpty]);
/// [validate] can add more.
Future<String?> dfPrompt(
  BuildContext context, {
  required String title,
  String initial = '',
  String label = 'Name',
  String confirm = 'Save',
  int? maxLength,
  bool code = false,
  bool allowEmpty = false,
  String? Function(String value)? validate,
}) =>
    showDialog<String>(
      context: context,
      builder: (d) => DfLocal<DfPromptController>(
        create: () => DfPromptController(initial, label, validate, allowEmpty),
        builder: (c) {
          void submit() {
            final v = c.submit();
            if (v != null) Navigator.pop(d, v);
          }

          return AlertDialog(
            title: Text(title),
            scrollable: true,
            content: TextField(
              key: const ValueKey('api-prompt-field'),
              controller: c.text,
              autofocus: true,
              maxLength: maxLength,
              autocorrect: !code,
              enableSuggestions: !code,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(labelText: label, errorText: c.error, errorMaxLines: 3),
              onChanged: (_) => c.clearError(),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
              FilledButton(key: const ValueKey('api-prompt-ok'), onPressed: submit, child: Text(confirm)),
            ],
          );
        },
      ),
    );

/// Local state of [dfPrompt]: the typed text and its validation error.
class DfPromptController extends GetxController {
  DfPromptController(this._initial, this._label, this._validate, this._allowEmpty);
  final bool _allowEmpty;
  final String _initial;
  final String _label;
  final String? Function(String value)? _validate;
  late final TextEditingController text;
  String? error;

  @override
  void onInit() {
    super.onInit();
    text = TextEditingController(text: _initial)..selection = TextSelection(baseOffset: 0, extentOffset: _initial.length);
  }

  void clearError() {
    if (error == null) return;
    error = null;
    update();
  }

  /// The trimmed value, or null (showing why) when it is not acceptable.
  String? submit() {
    final v = text.text.trim();
    error = v.isEmpty && !_allowEmpty ? '$_label is required' : _validate?.call(v);
    if (error == null) return v;
    update();
    return null;
  }

  @override
  void onClose() {
    text.dispose();
    super.onClose();
  }
}
