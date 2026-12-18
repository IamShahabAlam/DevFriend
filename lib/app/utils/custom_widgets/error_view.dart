import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Replaces Flutter's red error box: a readable message, technical details only in debug builds.
class ErrorView extends StatelessWidget {
  const ErrorView({super.key, required this.details});
  final FlutterErrorDetails details;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, color: Color(0xFFB91C1C), size: 32),
              const SizedBox(height: 8),
              const Text('This part of the screen could not be displayed.', textAlign: TextAlign.center),
              if (kDebugMode) ...[const SizedBox(height: 8), Text(details.exceptionAsString(), style: const TextStyle(fontSize: 11), maxLines: 6, overflow: TextOverflow.ellipsis)],
            ],
          ),
        ),
      ),
    );
  }
}
