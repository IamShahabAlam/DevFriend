import 'dart:io';

import 'package:dio/dio.dart';
import 'package:get/get.dart';

import '../../../domain/platform/contracts/device_source.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../domain/device_lab/device_format.dart';

/// Optional public IP lookup (DEV-07). Runs only on an explicit user tap after the endpoint has been
/// disclosed. The result stays in memory for this app session and is a sensitive field (excluded from
/// reports unless opted in).
class PublicIpService extends GetxService {
  PublicIpService({this.endpoint = defaultEndpoint, Dio? dio}) : _dio = dio ?? Dio();

  static PublicIpService get to => Get.isRegistered<PublicIpService>() ? Get.find() : Get.put(PublicIpService(), permanent: true);

  /// Plain-text "what is my IP" endpoint (returns only the caller's public IPv4 address).
  /// Listed in the module report for product-owner approval.
  static const defaultEndpoint = 'https://api.ipify.org';

  final String endpoint;
  final Dio _dio;
  final result = Rxn<DeviceField>();
  final busy = false.obs;
  final error = RxnString();

  String get host => Uri.parse(endpoint).host;

  /// Returns the address, or throws with a human message.
  Future<String> lookup() async {
    busy.value = true;
    error.value = null;
    try {
      final r = await _dio.get<String>(
        endpoint,
        options: Options(responseType: ResponseType.plain, sendTimeout: const Duration(seconds: 8), receiveTimeout: const Duration(seconds: 8)),
      );
      final text = (r.data ?? '').trim();
      if (text.length > 64 || InternetAddress.tryParse(text) == null) throw const FormatException('Unexpected response');
      result.value = DeviceField(
        key: DevKeys.publicIp,
        label: 'Public IP',
        value: text,
        source: FieldSource.external,
        sensitive: true,
        note: 'Reported by $host at ${DateTime.now().toUtc().toIso8601String()}',
      );
      return text;
    } on DioException catch (e) {
      Logger.logs('Public IP lookup failed: ${e.type}', name: 'DeviceLab');
      final msg = switch (e.type) {
        DioExceptionType.connectionTimeout || DioExceptionType.receiveTimeout || DioExceptionType.sendTimeout => 'The lookup timed out. Check the connection and try again.',
        DioExceptionType.connectionError => 'No connection to $host. You may be offline.',
        DioExceptionType.badResponse => '$host answered with HTTP ${e.response?.statusCode}.',
        _ => 'The lookup failed. Try again later.',
      };
      error.value = msg;
      throw Exception(msg);
    } on FormatException {
      error.value = '$host returned an unexpected answer.';
      throw Exception(error.value);
    } finally {
      busy.value = false;
    }
  }

  void clear() {
    result.value = null;
    error.value = null;
  }
}
