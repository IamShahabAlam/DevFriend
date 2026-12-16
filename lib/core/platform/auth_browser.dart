import 'package:flutter/services.dart';

/// Opens an authorization URL in the system browser and returns the redirect that came back to the app.
///
/// Android launches the default browser and receives the private-use-scheme redirect in a dedicated,
/// non-UI activity; iOS uses `ASWebAuthenticationSession`. Neither embeds a web view, so the app never sees
/// the user's password. Returns null when the user closes the browser without finishing.
abstract class AuthBrowser {
  Future<Uri?> authorize(Uri url, {required String callbackScheme});
}

/// Thrown when the browser cannot be opened at all (no browser, platform error).
class AuthBrowserException implements Exception {
  AuthBrowserException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Channel `devfriend/auth_browser` (Android: `bridge/AuthBrowserBridge.kt`, iOS: `AuthBrowserBridge` in
/// `AppDelegate.swift`). Method `authorize({url, callbackScheme})` → the full redirect URL, or null when the
/// user cancelled.
class ChannelAuthBrowser implements AuthBrowser {
  const ChannelAuthBrowser();

  static const _channel = MethodChannel('devfriend/auth_browser');

  @override
  Future<Uri?> authorize(Uri url, {required String callbackScheme}) async {
    try {
      final r = await _channel.invokeMethod<String>('authorize', {'url': url.toString(), 'callbackScheme': callbackScheme});
      return r == null ? null : Uri.tryParse(r);
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') return null;
      throw AuthBrowserException(e.message ?? 'The browser could not be opened.');
    } on MissingPluginException {
      throw AuthBrowserException('Browser sign-in is not available on this platform.');
    }
  }
}
