import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores secrets (API keys, bot tokens) in the Android Keystore-backed
/// secure storage instead of plain SharedPreferences.
///
/// Values saved by older versions of the app in SharedPreferences are
/// migrated automatically the first time they are read.
class SecureStore {
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  static Future<String?> read(String key) async {
    try {
      final value = await _storage.read(key: key);
      if (value != null && value.isNotEmpty) return value;
    } catch (_) {
      // fall through to the legacy location
    }

    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(key);
    if (legacy != null && legacy.isNotEmpty) {
      await write(key, legacy); // migrates and removes the plain copy
      return legacy;
    }
    return null;
  }

  static Future<void> write(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      if (value.isEmpty) {
        await _storage.delete(key: key);
      } else {
        await _storage.write(key: key, value: value);
      }
      await prefs.remove(key); // never keep a plain-text copy
    } catch (_) {
      // Secure storage unavailable on this device: keep the app working.
      await prefs.setString(key, value);
    }
  }
}
