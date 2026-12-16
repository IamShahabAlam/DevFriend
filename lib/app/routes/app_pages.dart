/// Route name constants (baseline pattern). Every route listed here must have a GetPage registered in
/// `app_routes.dart` (enforced by test/app/routes_test.dart).
class PageNames {
  PageNames._();

  // App shell
  static const shell = '/';
  static const search = '/search';
  static const sessions = '/sessions';
  static const backup = '/settings/backup';
  static const permissions = '/settings/permissions';
  static const storage = '/settings/storage';
  static const about = '/settings/about';
  static const customizeQuick = '/home/quick-actions';

  // Network Lab
  static const network = '/net';
  static const netSpeedTest = '/net/speed-test';
  static const netProfiles = '/net/profiles';
  static const netMonitor = '/net/monitor';
  static const netScope = '/net/scope';
  static const netAdvanced = '/net/advanced';
  static const netSession = '/net/session';

  // Location Lab
  static const location = '/loc';
  static const locRoute = '/loc/route';
  static const locGeofence = '/loc/geofence';
  static const locSaved = '/loc/saved';
  static const locPicker = '/loc/picker';
  static const locSetup = '/loc/setup';

  // Device Lab
  static const device = '/dev';
  static const devDetail = '/dev/detail';
  static const devDeveloper = '/dev/developer';
  static const devHardware = '/dev/hardware';
  static const devApps = '/dev/apps';
  static const devReport = '/dev/report';

  // API Lab
  static const api = '/api';
  static const apiRequest = '/api/request';
  static const apiImport = '/api/import';
  static const apiEnvironments = '/api/environments';
  static const apiRunner = '/api/runner';
  static const apiHistory = '/api/history';
  static const apiCollection = '/api/collection';
  static const apiSearch = '/api/search';
  static const apiResponse = '/api/response';
  static const apiPostman = '/api/postman';

  // UI Inspector
  static const inspector = '/ui';
  static const uiWorkspace = '/ui/workspace';
  static const uiContrast = '/ui/contrast';
  static const uiCompare = '/ui/compare';
  static const uiAnnotate = '/ui/annotate';
  static const uiColors = '/ui/colors';

  // Dev Toolkit
  static const toolkit = '/kit';
  static const kitJson = '/kit/json';
  static const kitBase64 = '/kit/base64';
  static const kitUrl = '/kit/url';
  static const kitRegex = '/kit/regex';
  static const kitDiff = '/kit/diff';
  static const kitQr = '/kit/qr';
  static const kitBarcode = '/kit/barcode';
  static const kitJwt = '/kit/jwt';
  static const kitUuid = '/kit/uuid';
  static const kitHash = '/kit/hash';
  static const kitTime = '/kit/time';
  static const kitCalc = '/kit/calc';
  static const kitUnits = '/kit/units';
  static const kitPing = '/kit/ping';
  static const kitDns = '/kit/dns';
  static const kitTls = '/kit/tls';
  static const kitImage = '/kit/image';
  static const kitOcr = '/kit/ocr';
  static const kitSnippets = '/kit/snippets';

  /// Every route above (used by the routes test). Keep in sync when adding a constant.
  static const all = [
    shell,
    search,
    sessions,
    backup,
    permissions,
    storage,
    about,
    customizeQuick,
    network,
    netSpeedTest,
    netProfiles,
    netMonitor,
    netScope,
    netAdvanced,
    netSession,
    location,
    locRoute,
    locGeofence,
    locSaved,
    locPicker,
    locSetup,
    device,
    devDetail,
    devDeveloper,
    devHardware,
    devApps,
    devReport,
    api,
    apiRequest,
    apiImport,
    apiEnvironments,
    apiRunner,
    apiHistory,
    apiCollection,
    apiSearch,
    apiResponse,
    apiPostman,
    inspector,
    uiWorkspace,
    uiContrast,
    uiCompare,
    uiAnnotate,
    uiColors,
    toolkit,
    kitJson,
    kitBase64,
    kitUrl,
    kitRegex,
    kitDiff,
    kitQr,
    kitBarcode,
    kitJwt,
    kitUuid,
    kitHash,
    kitTime,
    kitCalc,
    kitUnits,
    kitPing,
    kitDns,
    kitTls,
    kitImage,
    kitOcr,
    kitSnippets,
  ];
}
