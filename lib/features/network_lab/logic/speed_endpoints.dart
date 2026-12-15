import 'dart:io' show InternetAddress, InternetAddressType;

/// Speed-test provider adapter (spec §6.5): endpoints come only from user settings, never a silent default.
class SpeedTestProvider {
  SpeedTestProvider({required this.downloadTemplate, this.uploadUrl});

  static const bytesPlaceholder = '{bytes}';
  static const cloudflareDownload = 'https://speed.cloudflare.com/__down?bytes={bytes}';
  static const cloudflareUpload = 'https://speed.cloudflare.com/__up';

  /// Download URL. If it contains `{bytes}`, the requested payload size is substituted; otherwise the URL
  /// is fetched as-is (e.g. a static test file) and the transfer stops at the configured byte cap.
  final String downloadTemplate;

  /// Upload URL accepting a POSTed octet stream, or `null` when upload is not configured.
  final String? uploadUrl;

  /// Builds a provider from the two settings, or `null` when the download URL is not configured/invalid.
  static SpeedTestProvider? fromSettings(String download, String upload) {
    if (download.trim().isEmpty || validate(download, download: true) != null) return null;
    final up = upload.trim();
    return SpeedTestProvider(downloadTemplate: download.trim(), uploadUrl: up.isEmpty || validate(up, download: false) != null ? null : up);
  }

  Uri get _base => Uri.parse(downloadTemplate.replaceAll(bytesPlaceholder, '0'));
  String get host => _base.host;
  bool get isTemplate => downloadTemplate.contains(bytesPlaceholder);
  bool get isCloudflare => host == 'speed.cloudflare.com';
  bool get isLocal => isLocalHost(host);

  String get name => isCloudflare ? 'Cloudflare speed test (speed.cloudflare.com)' : 'Custom endpoint ($host)';

  Uri downloadUri(int bytes) => Uri.parse(downloadTemplate.replaceAll(bytesPlaceholder, '$bytes'));
  Uri? get uploadUri => uploadUrl == null ? null : Uri.parse(uploadUrl!);

  /// Latency probe: a zero-byte download for templates (GET), otherwise a HEAD of the download URL.
  Uri get latencyUri => isTemplate ? downloadUri(0) : Uri.parse(downloadTemplate);
  bool get latencyUsesHead => !isTemplate;

  /// Validates a user-entered endpoint. HTTPS is required, except plain HTTP to loopback/private
  /// addresses (a local test server). Credentials in URLs are rejected.
  static String? validate(String url, {required bool download}) {
    final s = url.trim();
    if (s.isEmpty) return 'Enter a URL';
    final u = Uri.tryParse(s.replaceAll(bytesPlaceholder, '0'));
    if (u == null || !u.hasScheme || u.host.isEmpty) return 'Enter a full URL starting with https://';
    if (u.scheme != 'https' && u.scheme != 'http') return 'Only https:// URLs are supported';
    if (u.userInfo.isNotEmpty) return 'Do not put credentials in the URL';
    if (u.scheme == 'http' && !isLocalHost(u.host)) return 'Use https:// (plain http is only allowed for local/private test servers)';
    if (!download && s.contains(bytesPlaceholder)) return '{bytes} is only used in the download URL';
    return null;
  }

  static bool isLocalHost(String host) {
    if (host == 'localhost') return true;
    final ip = InternetAddress.tryParse(host.replaceAll('[', '').replaceAll(']', ''));
    if (ip == null) return false;
    if (ip.isLoopback || ip.isLinkLocal) return true;
    final b = ip.rawAddress;
    if (ip.type == InternetAddressType.IPv4) {
      return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] <= 31) || (b[0] == 192 && b[1] == 168);
    }
    return (b[0] & 0xfe) == 0xfc; // IPv6 unique local fc00::/7
  }
}

/// Speed-test limits (spec §6.5 defaults: 10 s and 25 MB per direction, whichever comes first).
class SpeedTestLimits {
  const SpeedTestLimits({this.maxDuration = const Duration(seconds: 10), this.maxBytes = 25 * 1000 * 1000, this.warmup = const Duration(seconds: 1), this.latencySamples = 8});

  final Duration maxDuration;
  final int maxBytes;
  final Duration warmup;
  final int latencySamples; // the first sample (connection setup) is discarded

  /// Worst-case data use of one full run (both directions at the byte cap).
  int estimatedMaxBytes({required bool upload}) => maxBytes * (upload ? 2 : 1) + latencySamples * 2000;
}
