import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists and exposes Human-in-the-Loop (HITL) timeout and screenshot privacy
/// preferences across [SettingsScreen], [TelegramService], [InAppHitlService],
/// and [TaskExecutor].
class HitlSettingsService {
  static final HitlSettingsService _instance = HitlSettingsService._internal();
  factory HitlSettingsService() => _instance;
  HitlSettingsService._internal();

  static const String prefTimeoutMinutes = 'hitl_timeout_minutes';
  static const String prefAllowScreenshots = 'hitl_allow_screenshots';

  static const int minTimeoutMinutes = 5;
  static const int maxTimeoutMinutes = 300;
  static const int defaultTimeoutMinutes = 10;
  static const bool defaultAllowScreenshots = true;

  int _timeoutMinutes = defaultTimeoutMinutes;
  bool _allowScreenshots = defaultAllowScreenshots;
  bool _initialized = false;

  int get timeoutMinutes => _timeoutMinutes;
  Duration get timeoutDuration => Duration(minutes: _timeoutMinutes);
  bool get allowScreenshots => _allowScreenshots;

  @visibleForTesting
  void configureForTest({
    int timeoutMinutes = defaultTimeoutMinutes,
    bool allowScreenshots = defaultAllowScreenshots,
    bool initialized = true,
  }) {
    _timeoutMinutes =
        timeoutMinutes.clamp(minTimeoutMinutes, maxTimeoutMinutes);
    _allowScreenshots = allowScreenshots;
    _initialized = initialized;
  }

  Future<void> init({bool forceReload = false}) async {
    if (_initialized && !forceReload) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedTimeout = prefs.getInt(prefTimeoutMinutes);
      if (savedTimeout != null) {
        _timeoutMinutes =
            savedTimeout.clamp(minTimeoutMinutes, maxTimeoutMinutes);
      } else {
        _timeoutMinutes = defaultTimeoutMinutes;
      }
      _allowScreenshots =
          prefs.getBool(prefAllowScreenshots) ?? defaultAllowScreenshots;
      _initialized = true;
    } catch (_) {
      _initialized = true;
    }
  }

  Future<void> saveSettings({
    int? timeoutMinutes,
    bool? allowScreenshots,
  }) async {
    if (timeoutMinutes != null) {
      _timeoutMinutes =
          timeoutMinutes.clamp(minTimeoutMinutes, maxTimeoutMinutes);
    }
    if (allowScreenshots != null) {
      _allowScreenshots = allowScreenshots;
    }
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(prefTimeoutMinutes, _timeoutMinutes);
      await prefs.setBool(prefAllowScreenshots, _allowScreenshots);
    } catch (_) {}
  }
}
