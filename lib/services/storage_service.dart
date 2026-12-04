import 'package:shared_preferences/shared_preferences.dart';
import 'token_storage_backend.dart';

class StorageService {
  static const String _keyServer = 'server';
  static const String _keyUsername = 'username';
  static const String _keyUserId = 'userId';
  static const String _keyToken = 'token';
  static const String _keyLastContactsSync = 'last_contacts_sync';

  static Future<void> _writeValue(String key, String value) async {
    await TokenStorageBackend.write(key, value);
  }

  static Future<String?> _readValue(String key) async {
    return TokenStorageBackend.read(key);
  }

  static Future<void> _deleteValue(String key) async {
    await TokenStorageBackend.delete(key);
  }

  static Future<void> saveServer(String server) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyServer, server);
  }
  static Future<String?> getServer() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyServer);
  }

  static Future<void> saveUsername(String username) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyUsername, username);
  }
  static Future<String?> getUsername() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyUsername);
  }

  static Future<void> saveUserId(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyUserId, userId);
  }
  static Future<String?> getUserId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyUserId);
  }

  static Future<void> saveLastContactsSync(int timestamp) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyLastContactsSync, timestamp);
  }

  static Future<int> getLastContactsSync() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyLastContactsSync) ?? 0;
  }

  static Future<void> saveToken(String token) async {
    await _writeValue(_keyToken, token);
  }

  static Future<String?> getToken() async {
    return await _readValue(_keyToken);
  }

  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyServer);
    await prefs.remove(_keyUsername);
    await prefs.remove(_keyUserId);
    await prefs.remove(_keyLastContactsSync);
    await _deleteValue(_keyToken);
  }

  static Future<void> savePendingReply(String chatKey, String text) async {
    await _writeValue('pending_reply_chat', chatKey);
    await _writeValue('pending_reply_text', text);
  }

  static Future<Map<String, String>?> getPendingReply() async {
    final chat = await _readValue('pending_reply_chat');
    final text = await _readValue('pending_reply_text');
    if (chat != null && text != null) {
      await _deleteValue('pending_reply_chat');
      await _deleteValue('pending_reply_text');
      return {'chatKey': chat, 'text': text};
    }
    return null;
  }
}
