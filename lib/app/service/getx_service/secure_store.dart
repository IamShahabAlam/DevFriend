import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// OS-backed secret storage (Android Keystore / iOS Keychain). Holds encryption keys and secret values
/// (API secrets, secret snippets). Hive only stores *references* (`secretRef`) to these entries.
abstract class SecureStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
}

class OsSecureStore implements SecureStore {
  OsSecureStore() : _s = const FlutterSecureStorage(aOptions: AndroidOptions(), iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device));

  final FlutterSecureStorage _s;

  @override
  Future<String?> read(String key) => _s.read(key: key);

  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _s.delete(key: key);

  @override
  Future<void> deleteAll() => _s.deleteAll();
}

/// In-memory implementation for tests (never used in production builds).
class MemorySecureStore implements SecureStore {
  final Map<String, String> data = {};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;

  @override
  Future<void> delete(String key) async => data.remove(key);

  @override
  Future<void> deleteAll() async => data.clear();
}
