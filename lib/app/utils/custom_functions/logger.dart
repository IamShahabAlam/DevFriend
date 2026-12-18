import 'dart:developer';

import 'package:flutter/foundation.dart';

/// Debug-only logging (baseline pattern). Never log secrets, request bodies or locations: call
/// [Redactor.redact] first when logging user-supplied data.
class Logger {
  Logger._();

  static void logs(Object? message, {String name = 'DevFriend'}) {
    if (kDebugMode) log(message.toString(), name: name);
  }
}
