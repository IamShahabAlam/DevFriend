import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../domain/dev_toolkit/net_tools.dart';

class KitNet {
  KitNet._();

  /// True only when the OS reports no network transport at all (a captive or broken network still
  /// counts as "online" here; the request itself then reports the real error).
  static Future<bool> offline() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return r.isEmpty || r.every((e) => e == ConnectivityResult.none);
    } catch (e) {
      Logger.logs('KitNet.offline: $e');
      return false;
    }
  }

  static const offlineMessage = 'This device has no network connection. Connect to Wi-Fi or mobile data and try again.';
}

/// Failure banner with the distinguishing category (DNS / connect / timeout / TLS ...).
class NetFailureBanner extends StatelessWidget {
  const NetFailureBanner(this.error, {super.key, this.onRetry});
  final NetError error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => DfBanner(
        error.message,
        title: error.kind.label,
        tone: error.kind == NetFailure.cancelled ? DfTone.neutral : DfTone.error,
        action: onRetry == null ? null : 'Try again',
        onAction: onRetry,
      );
}
