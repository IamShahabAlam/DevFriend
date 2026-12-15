import 'package:get/get.dart';

import '../../app/navigation.dart';
import '../../app/routes/app_pages.dart';
import 'data/snippet_search_provider.dart';
import 'views/barcode_view.dart';
import 'views/base64_view.dart';
import 'views/calc_view.dart';
import 'views/catalog_view.dart';
import 'views/diff_view.dart';
import 'views/dns_view.dart';
import 'views/hash_view.dart';
import 'views/image_view.dart';
import 'views/json_view.dart';
import 'views/jwt_view.dart';
import 'views/ocr_view.dart';
import 'views/ping_view.dart';
import 'views/qr_view.dart';
import 'views/regex_view.dart';
import 'views/snippets_view.dart';
import 'views/time_view.dart';
import 'views/tls_view.dart';
import 'views/units_view.dart';
import 'views/url_view.dart';
import 'views/uuid_view.dart';

/// Dev Toolkit pages. Every PageNames route of this module must be registered here.
List<GetPage<dynamic>> devToolkitPages() => [
      GetPage(name: PageNames.toolkit, page: () => const ToolkitCatalogView(), binding: ToolkitCatalogBinding()),
      GetPage(name: PageNames.kitJson, page: () => const JsonToolView(), binding: JsonToolBinding()),
      GetPage(name: PageNames.kitBase64, page: () => const Base64View(), binding: Base64Binding()),
      GetPage(name: PageNames.kitUrl, page: () => const UrlToolView(), binding: UrlToolBinding()),
      GetPage(name: PageNames.kitRegex, page: () => const RegexView(), binding: RegexBinding()),
      GetPage(name: PageNames.kitDiff, page: () => const DiffView(), binding: DiffBinding()),
      GetPage(name: PageNames.kitQr, page: () => const QrView(), binding: QrBinding()),
      GetPage(name: PageNames.kitBarcode, page: () => const BarcodeView(), binding: BarcodeBinding()),
      GetPage(name: PageNames.kitJwt, page: () => const JwtView(), binding: JwtBinding()),
      GetPage(name: PageNames.kitUuid, page: () => const UuidView(), binding: UuidBinding()),
      GetPage(name: PageNames.kitHash, page: () => const HashView(), binding: HashBinding()),
      GetPage(name: PageNames.kitTime, page: () => const TimeView(), binding: TimeBinding()),
      GetPage(name: PageNames.kitCalc, page: () => const CalcView(), binding: CalcBinding()),
      GetPage(name: PageNames.kitUnits, page: () => const UnitsView(), binding: UnitsBinding()),
      GetPage(name: PageNames.kitPing, page: () => const PingView(), binding: PingBinding()),
      GetPage(name: PageNames.kitDns, page: () => const DnsView(), binding: DnsBinding()),
      GetPage(name: PageNames.kitTls, page: () => const TlsView(), binding: TlsBinding()),
      GetPage(name: PageNames.kitImage, page: () => const ImageToolView(), binding: ImageToolBinding()),
      GetPage(name: PageNames.kitOcr, page: () => const OcrView(), binding: OcrBinding()),
      GetPage(name: PageNames.kitSnippets, page: () => const SnippetsView(), binding: SnippetsBinding()),
    ];

/// Called once at startup from InitBindings, after the core services and engines are ready.
/// Registers the snippet search provider (title/tags/language only). Boxes open lazily on first use.
Future<void> registerDevToolkitServices() async {
  SearchService.to.register(SnippetSearchProvider());
}
