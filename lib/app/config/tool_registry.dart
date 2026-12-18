import 'package:flutter/material.dart';

import '../../routes/app_pages.dart';

/// Platform support of a tool, shown as a capability hint (runtime checks still decide availability).
enum ToolPlatform { both, androidOnly, androidLive }

class ModuleDef {
  const ModuleDef({required this.id, required this.title, required this.subtitle, required this.icon, required this.route});
  final String id; // NET, LOC, DEV, API, UI, KIT
  final String title;
  final String subtitle;
  final IconData icon;
  final String route;
}

class ToolDef {
  const ToolDef({
    required this.id,
    required this.module,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.route,
    this.keywords = const [],
    this.features = const [],
    this.group,
    this.platform = ToolPlatform.both,
    this.arguments,
  });

  final String id; // stable, persisted in favorites/recents: never rename
  final String module;
  final String title;
  final String subtitle;
  final IconData icon;
  final String route;
  final List<String> keywords; // synonyms for search (spec §3.2)
  final List<String> features; // feature IDs from the spec
  final String? group; // Dev Toolkit grouping
  final ToolPlatform platform;
  final Object? arguments;
}

/// Single source of truth for modules and tools (Home, Tools, Favorites, Search).
class ToolRegistry {
  ToolRegistry._();

  static const modules = <ModuleDef>[
    ModuleDef(id: 'NET', title: 'Network Lab', subtitle: 'Speed, latency & connectivity', icon: Icons.wifi_rounded, route: PageNames.network),
    ModuleDef(id: 'LOC', title: 'Location Lab', subtitle: 'GPS, routes & geofencing', icon: Icons.route_rounded, route: PageNames.location),
    ModuleDef(id: 'DEV', title: 'Device Lab', subtitle: 'Device health & diagnostics', icon: Icons.smartphone_rounded, route: PageNames.device),
    ModuleDef(id: 'API', title: 'API Lab', subtitle: 'Collections, requests & tests', icon: Icons.data_object_rounded, route: PageNames.api),
    ModuleDef(id: 'UI', title: 'UI Inspector', subtitle: 'Measure, sample & compare', icon: Icons.straighten_rounded, route: PageNames.inspector),
    ModuleDef(id: 'KIT', title: 'Dev Toolkit', subtitle: '19 everyday utilities', icon: Icons.handyman_rounded, route: PageNames.toolkit),
  ];

  static ModuleDef module(String id) => modules.firstWhere((m) => m.id == id);

  static const tools = <ToolDef>[
    // ── Network Lab ──────────────────────────────────────────────
    ToolDef(id: 'net.home', module: 'NET', title: 'Network Lab', subtitle: 'Overview, presets & simulation', icon: Icons.wifi_rounded, route: PageNames.network,
        keywords: ['network', 'connection', 'slow internet', 'speed limit', 'throttle', 'bandwidth', 'latency', 'offline', 'packet loss', 'jitter', 'intermittent', 'flaky connection', 'block domain', 'block ip', 'dns failure', 'nxdomain'],
        features: ['NET-02', 'NET-03', 'NET-04', 'NET-05', 'NET-06', 'NET-08', 'NET-09', 'NET-10', 'NET-12']),
    ToolDef(id: 'net.speedtest', module: 'NET', title: 'Speed test', subtitle: 'Download, upload, latency & jitter', icon: Icons.speed_rounded, route: PageNames.netSpeedTest,
        keywords: ['speed test', 'bandwidth', 'mbps', 'ping', 'internet speed'], features: ['NET-01']),
    ToolDef(id: 'net.profiles', module: 'NET', title: 'Network profiles', subtitle: 'Saved simulation presets', icon: Icons.tune_rounded, route: PageNames.netProfiles,
        keywords: ['preset', 'profile', 'slow', 'offline profile'], features: ['NET-07']),
    ToolDef(id: 'net.monitor', module: 'NET', title: 'Network monitor', subtitle: 'Transport, reachability & switching', icon: Icons.network_check_rounded, route: PageNames.netMonitor,
        keywords: ['wifi', 'cellular', 'mobile data', 'switch network', 'reachability', 'ip address'], features: ['NET-11', 'NET-12']),

    // ── Location Lab ─────────────────────────────────────────────
    ToolDef(id: 'loc.home', module: 'LOC', title: 'Mock GPS', subtitle: 'Static mock location', icon: Icons.location_on_rounded, route: PageNames.location,
        keywords: ['fake gps', 'mock location', 'gps', 'location', 'coordinates', 'latitude', 'longitude'], features: ['LOC-01', 'LOC-02', 'LOC-08', 'LOC-11'], platform: ToolPlatform.androidLive),
    ToolDef(id: 'loc.route', module: 'LOC', title: 'Route simulator', subtitle: 'Move along waypoints at a set speed', icon: Icons.route_rounded, route: PageNames.locRoute,
        keywords: ['route', 'journey', 'gps route', 'waypoints', 'driving', 'walking', 'speed'], features: ['LOC-03', 'LOC-04', 'LOC-05', 'LOC-09', 'LOC-10'], platform: ToolPlatform.androidLive),
    ToolDef(id: 'loc.geofence', module: 'LOC', title: 'Geofence tester', subtitle: 'Boundaries, distances & transitions', icon: Icons.radar_rounded, route: PageNames.locGeofence,
        keywords: ['geofence', 'boundary', 'radius', 'enter exit'], features: ['LOC-07']),
    ToolDef(id: 'loc.saved', module: 'LOC', title: 'Saved places & routes', subtitle: 'GPX/KML import/export, recording', icon: Icons.bookmarks_rounded, route: PageNames.locSaved,
        keywords: ['gpx', 'kml', 'saved places', 'record route', 'import route'], features: ['LOC-06', 'LOC-12', 'LOC-13']),

    // ── Device Lab ───────────────────────────────────────────────
    ToolDef(id: 'dev.home', module: 'DEV', title: 'Device Lab', subtitle: 'Live device snapshot', icon: Icons.smartphone_rounded, route: PageNames.device,
        keywords: ['device model', 'device info', 'ram', 'memory', 'storage', 'battery', 'cpu', 'os version', 'display', 'resolution', 'android version'], features: ['DEV-01', 'DEV-03', 'DEV-04', 'DEV-05', 'DEV-06', 'DEV-07', 'DEV-08', 'DEV-09', 'DEV-13']),
    ToolDef(id: 'dev.developer', module: 'DEV', title: 'Developer settings', subtitle: 'Developer options & debugging', icon: Icons.developer_mode_rounded, route: PageNames.devDeveloper,
        keywords: ['developer options', 'usb debugging', 'wireless debugging', 'adb', 'show taps'], features: ['DEV-02', 'UI-10', 'UI-11']),
    ToolDef(id: 'dev.hardware', module: 'DEV', title: 'Hardware tests', subtitle: 'Touch, display, camera, mic, sensors', icon: Icons.memory_rounded, route: PageNames.devHardware,
        keywords: ['touch test', 'dead pixel', 'camera test', 'microphone', 'speaker', 'sensor', 'vibration', 'accelerometer', 'gyroscope'], features: ['DEV-12']),
    ToolDef(id: 'dev.apps', module: 'DEV', title: 'Apps & permissions', subtitle: 'Visible apps and permission status', icon: Icons.apps_rounded, route: PageNames.devApps,
        keywords: ['installed apps', 'package name', 'app version', 'permissions'], features: ['DEV-10', 'DEV-11'], platform: ToolPlatform.androidOnly),
    ToolDef(id: 'dev.report', module: 'DEV', title: 'Diagnostic report', subtitle: 'Copy, share or save a report', icon: Icons.summarize_rounded, route: PageNames.devReport,
        keywords: ['report', 'diagnostics', 'share device info'], features: ['DEV-14']),

    // ── API Lab ──────────────────────────────────────────────────
    ToolDef(id: 'api.home', module: 'API', title: 'API Lab', subtitle: 'Collections & environments', icon: Icons.data_object_rounded, route: PageNames.api,
        keywords: ['api', 'postman', 'collections', 'rest', 'http', 'endpoint'], features: ['API-05']),
    ToolDef(id: 'api.request', module: 'API', title: 'API test', subtitle: 'New HTTP request', icon: Icons.send_rounded, route: PageNames.apiRequest,
        keywords: ['api test', 'http request', 'get', 'post', 'send request', 'rest client', 'curl'], features: ['API-07', 'API-08', 'API-09', 'API-10']),
    ToolDef(id: 'api.import', module: 'API', title: 'Import collection', subtitle: 'Postman, cURL, OpenAPI, ZIP', icon: Icons.file_download_rounded, route: PageNames.apiImport,
        keywords: ['postman', 'import', 'openapi', 'swagger', 'curl', 'collection'], features: ['API-01', 'API-02', 'API-03', 'API-04']),
    ToolDef(id: 'api.postman', module: 'API', title: 'Postman', subtitle: 'Import files or connect and sync', icon: Icons.cloud_sync_rounded, route: PageNames.apiPostman,
        keywords: ['postman', 'sync', 'connect postman', 'api key', 'workspace', 'publish'], features: ['API-01', 'API-02']),
    ToolDef(id: 'api.environments', module: 'API', title: 'Environments', subtitle: 'Variables, globals & secrets', icon: Icons.layers_rounded, route: PageNames.apiEnvironments,
        keywords: ['environment', 'variables', 'globals', 'base url'], features: ['API-02', 'API-06']),
    ToolDef(id: 'api.runner', module: 'API', title: 'Collection runner', subtitle: 'Run requests in sequence', icon: Icons.playlist_play_rounded, route: PageNames.apiRunner,
        keywords: ['runner', 'run collection', 'batch', 'tests'], features: ['API-11', 'API-12']),
    ToolDef(id: 'api.history', module: 'API', title: 'History & responses', subtitle: 'Recent runs, saved responses, compare', icon: Icons.history_rounded, route: PageNames.apiHistory,
        keywords: ['history', 'saved response', 'compare responses', 'diff'], features: ['API-13', 'API-14', 'API-15']),

    // ── UI Inspector ─────────────────────────────────────────────
    ToolDef(id: 'ui.home', module: 'UI', title: 'UI Inspector', subtitle: 'Floating toolbox & screenshots', icon: Icons.straighten_rounded, route: PageNames.inspector,
        keywords: ['inspector', 'floating', 'overlay'], features: ['UI-01']),
    ToolDef(id: 'ui.ruler', module: 'UI', title: 'Pixel ruler', subtitle: 'Measure distances & rectangles', icon: Icons.straighten_rounded, route: PageNames.uiWorkspace, arguments: 'ruler',
        keywords: ['ruler', 'measure spacing', 'pixel', 'dp', 'distance', 'measure'], features: ['UI-02']),
    ToolDef(id: 'ui.picker', module: 'UI', title: 'Color picker', subtitle: 'Sample HEX, RGB & HSL', icon: Icons.colorize_rounded, route: PageNames.uiWorkspace, arguments: 'picker',
        keywords: ['pick color', 'color picker', 'eyedropper', 'hex', 'rgb'], features: ['UI-03']),
    ToolDef(id: 'ui.grid', module: 'UI', title: 'Alignment grid', subtitle: 'Rows, columns & guides', icon: Icons.grid_on_rounded, route: PageNames.uiWorkspace, arguments: 'grid',
        keywords: ['grid', 'alignment', 'guides', 'keyline'], features: ['UI-04']),
    ToolDef(id: 'ui.magnifier', module: 'UI', title: 'Magnifier', subtitle: 'Zoom 2x-8x', icon: Icons.zoom_in_rounded, route: PageNames.uiWorkspace, arguments: 'magnifier',
        keywords: ['magnifier', 'zoom', 'loupe'], features: ['UI-05']),
    ToolDef(id: 'ui.contrast', module: 'UI', title: 'Contrast checker', subtitle: 'WCAG contrast ratio', icon: Icons.contrast_rounded, route: PageNames.uiContrast,
        keywords: ['contrast', 'wcag', 'accessibility', 'aa', 'aaa'], features: ['UI-06']),
    ToolDef(id: 'ui.reference', module: 'UI', title: 'Reference overlay', subtitle: 'Overlay a design on a screenshot', icon: Icons.layers_rounded, route: PageNames.uiWorkspace, arguments: 'reference',
        keywords: ['reference', 'overlay design', 'mockup'], features: ['UI-07']),
    ToolDef(id: 'ui.compare', module: 'UI', title: 'Screenshot comparison', subtitle: 'Side-by-side, wipe & pixel diff', icon: Icons.compare_rounded, route: PageNames.uiCompare,
        keywords: ['compare screenshots', 'pixel diff', 'visual diff'], features: ['UI-08']),
    ToolDef(id: 'ui.annotate', module: 'UI', title: 'Annotate screenshot', subtitle: 'Arrows, boxes, redaction', icon: Icons.draw_rounded, route: PageNames.uiAnnotate,
        keywords: ['annotate', 'markup', 'redact', 'blur', 'screenshot'], features: ['UI-09']),
    ToolDef(id: 'ui.colors', module: 'UI', title: 'Colors & palettes', subtitle: 'History and saved colors', icon: Icons.palette_rounded, route: PageNames.uiColors,
        keywords: ['color history', 'palette', 'saved colors'], features: ['UI-03']),

    // ── Dev Toolkit (KIT-01..19) ─────────────────────────────────
    ToolDef(id: 'kit.json', module: 'KIT', group: 'Data & formatting', title: 'JSON formatter & validator', subtitle: 'Pretty-print, minify and validate JSON', icon: Icons.data_object_rounded, route: PageNames.kitJson,
        keywords: ['json', 'format json', 'prettify', 'minify', 'validate json'], features: ['KIT-01']),
    ToolDef(id: 'kit.base64', module: 'KIT', group: 'Data & formatting', title: 'Base64 encoder/decoder', subtitle: 'Text and files, URL-safe variant', icon: Icons.code_rounded, route: PageNames.kitBase64,
        keywords: ['base64', 'encode', 'decode'], features: ['KIT-04']),
    ToolDef(id: 'kit.url', module: 'KIT', group: 'Data & formatting', title: 'URL encode/decode', subtitle: 'Components and full URLs', icon: Icons.link_rounded, route: PageNames.kitUrl,
        keywords: ['url encode', 'percent encoding', 'url decode', 'escape'], features: ['KIT-05']),
    ToolDef(id: 'kit.regex', module: 'KIT', group: 'Data & formatting', title: 'Regex tester', subtitle: 'Patterns, flags and replacements', icon: Icons.manage_search_rounded, route: PageNames.kitRegex,
        keywords: ['regex', 'regular expression', 'pattern', 'match'], features: ['KIT-09']),
    ToolDef(id: 'kit.diff', module: 'KIT', group: 'Data & formatting', title: 'Text & file comparison', subtitle: 'Line diff with whitespace options', icon: Icons.difference_rounded, route: PageNames.kitDiff,
        keywords: ['diff', 'compare text', 'compare files'], features: ['KIT-11']),
    ToolDef(id: 'kit.qr', module: 'KIT', group: 'Codes, tokens & identity', title: 'QR generator & scanner', subtitle: 'Generate or scan QR codes', icon: Icons.qr_code_2_rounded, route: PageNames.kitQr,
        keywords: ['qr', 'qr code', 'scan qr'], features: ['KIT-02']),
    ToolDef(id: 'kit.barcode', module: 'KIT', group: 'Codes, tokens & identity', title: 'Barcode generator & validator', subtitle: 'EAN, UPC, Code 128, Code 39', icon: Icons.barcode_reader, route: PageNames.kitBarcode,
        keywords: ['barcode', 'ean', 'upc', 'code 128', 'scan barcode', 'check digit'], features: ['KIT-03']),
    ToolDef(id: 'kit.jwt', module: 'KIT', group: 'Codes, tokens & identity', title: 'JWT inspector', subtitle: 'Decode claims without verification', icon: Icons.key_rounded, route: PageNames.kitJwt,
        keywords: ['jwt', 'token', 'decode jwt', 'claims', 'bearer'], features: ['KIT-06']),
    ToolDef(id: 'kit.uuid', module: 'KIT', group: 'Codes, tokens & identity', title: 'UUID generator', subtitle: 'Secure UUID v4, single or batch', icon: Icons.fingerprint_rounded, route: PageNames.kitUuid,
        keywords: ['uuid', 'guid', 'unique id'], features: ['KIT-07']),
    ToolDef(id: 'kit.hash', module: 'KIT', group: 'Codes, tokens & identity', title: 'File hash generator', subtitle: 'SHA-256, SHA-512, MD5, SHA-1', icon: Icons.tag_rounded, route: PageNames.kitHash,
        keywords: ['hash', 'checksum', 'sha256', 'md5', 'sha1'], features: ['KIT-08']),
    ToolDef(id: 'kit.time', module: 'KIT', group: 'Time & numbers', title: 'Date & timestamp converter', subtitle: 'Unix, ISO 8601 and time zones', icon: Icons.schedule_rounded, route: PageNames.kitTime,
        keywords: ['timestamp', 'unix time', 'epoch', 'date', 'iso 8601', 'timezone'], features: ['KIT-10']),
    ToolDef(id: 'kit.calc', module: 'KIT', group: 'Time & numbers', title: 'Tax, discount & percentage', subtitle: 'Exact decimal calculators', icon: Icons.percent_rounded, route: PageNames.kitCalc,
        keywords: ['tax', 'vat', 'discount', 'percentage', 'calculator'], features: ['KIT-15']),
    ToolDef(id: 'kit.units', module: 'KIT', group: 'Time & numbers', title: 'Unit converter', subtitle: 'Storage, length, speed, temperature, time', icon: Icons.swap_horiz_rounded, route: PageNames.kitUnits,
        keywords: ['unit converter', 'mb', 'gb', 'km', 'miles', 'celsius'], features: ['KIT-16']),
    ToolDef(id: 'kit.ping', module: 'KIT', group: 'Network diagnostics', title: 'Connectivity / ping test', subtitle: 'TCP connect & HTTPS latency', icon: Icons.network_ping_rounded, route: PageNames.kitPing,
        keywords: ['ping', 'latency', 'reachability', 'connectivity'], features: ['KIT-12']),
    ToolDef(id: 'kit.dns', module: 'KIT', group: 'Network diagnostics', title: 'DNS lookup', subtitle: 'A, AAAA, CNAME, MX, TXT', icon: Icons.dns_rounded, route: PageNames.kitDns,
        keywords: ['dns', 'nslookup', 'dig', 'mx record', 'resolve'], features: ['KIT-13']),
    ToolDef(id: 'kit.tls', module: 'KIT', group: 'Network diagnostics', title: 'SSL/TLS certificate checker', subtitle: 'Issuer, validity and expiry', icon: Icons.verified_user_rounded, route: PageNames.kitTls,
        keywords: ['ssl', 'tls', 'certificate', 'https', 'expiry'], features: ['KIT-14']),
    ToolDef(id: 'kit.image', module: 'KIT', group: 'Images & text', title: 'Image utilities', subtitle: 'Resize, compress, convert', icon: Icons.image_rounded, route: PageNames.kitImage,
        keywords: ['resize image', 'compress image', 'convert image', 'png', 'jpeg', 'webp'], features: ['KIT-17']),
    ToolDef(id: 'kit.ocr', module: 'KIT', group: 'Images & text', title: 'OCR text extractor', subtitle: 'On-device text recognition', icon: Icons.document_scanner_rounded, route: PageNames.kitOcr,
        keywords: ['ocr', 'text recognition', 'extract text', 'scan text'], features: ['KIT-18']),
    ToolDef(id: 'kit.snippets', module: 'KIT', group: 'Images & text', title: 'Snippet library', subtitle: 'Saved code and text snippets', icon: Icons.bookmark_rounded, route: PageNames.kitSnippets,
        keywords: ['snippets', 'code snippets', 'notes', 'templates'], features: ['KIT-19']),
  ];

  static ToolDef? byId(String id) {
    for (final t in tools) {
      if (t.id == id) return t;
    }
    return null;
  }

  static List<ToolDef> ofModule(String module) => tools.where((t) => t.module == module).toList();

  /// Default quick actions on a fresh install (Home, customizable).
  static const defaultQuickActions = ['net.home', 'loc.home', 'api.request', 'ui.ruler'];

  /// Local, synonym-aware search. Ranks title prefix > title contains > keyword > subtitle/module.
  static List<ToolDef> search(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final words = q.split(RegExp(r'\s+'));
    final scored = <(ToolDef, int)>[];
    for (final t in tools) {
      final title = t.title.toLowerCase();
      final moduleTitle = module(t.module).title.toLowerCase();
      final hay = [title, t.subtitle.toLowerCase(), moduleTitle, ...t.keywords, ...t.features.map((f) => f.toLowerCase())].join(' | ');
      var score = 0;
      if (title.startsWith(q)) {
        score = 100;
      } else if (title.contains(q)) {
        score = 80;
      } else if (t.keywords.any((k) => k.startsWith(q) || k == q)) {
        score = 70;
      } else if (t.keywords.any((k) => k.contains(q))) {
        score = 60;
      } else if (words.every(hay.contains)) {
        score = 40;
      }
      if (score > 0) scored.add((t, score));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return scored.map((e) => e.$1).toList();
  }


  /// Terms suggested when a search has no results (spec: never an empty screen).
  static const searchSuggestions = ['slow internet', 'fake GPS', 'Postman', 'pick color', 'JWT', 'timestamp', 'device model', 'barcode'];
}
