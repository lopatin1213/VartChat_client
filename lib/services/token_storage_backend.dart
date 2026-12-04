import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Бэкенд защищённого хранения токена для Android/iOS/Windows/macOS.
///
/// В ветке для Linux этот файл заменён на реализацию через SharedPreferences,
/// поэтому сам пакет flutter_secure_storage там не подключается.
class TokenStorageBackend {
  static const _secureStorage = FlutterSecureStorage();

  static Future<void> write(String key, String value) async {
    await _secureStorage.write(key: key, value: value);
  }

  static Future<String?> read(String key) async {
    return _secureStorage.read(key: key);
  }

  static Future<void> delete(String key) async {
    await _secureStorage.delete(key: key);
  }
}
