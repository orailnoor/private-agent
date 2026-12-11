import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists background hardware access controls and non-destructive
/// built-in skill sync metadata.
class HardwareSettingsService {
  static final HardwareSettingsService _instance =
      HardwareSettingsService._internal();
  factory HardwareSettingsService() => _instance;
  HardwareSettingsService._internal();

  static const String _keyBgCamera = 'allow_bg_camera';
  static const String _keyBgMic = 'allow_bg_mic';
  static const String _keyBgLocation = 'allow_bg_location';
  static const String _keyBuiltinCatalogVersion = 'builtin_skill_catalog_version';
  static const String _keyPersonaSyncVersion = 'persona_skill_sync_version';
  static const String _keyDismissedBuiltins = 'dismissed_builtin_skill_ids';

  static const int currentBuiltinCatalogVersion = 2;

  bool _allowBackgroundCamera = true;
  bool _allowBackgroundMic = true;
  bool _allowBackgroundLocation = true;
  int _syncedBuiltinCatalogVersion = 0;
  int _syncedPersonaVersion = 0;
  Set<String> _dismissedBuiltinSkillIds = {};
  bool _loaded = false;
  bool _skipDiskIoForTest = false;

  final ValueNotifier<int> settingsChangedNotifier = ValueNotifier(0);

  bool get allowBackgroundCamera => _allowBackgroundCamera;
  bool get allowBackgroundMic => _allowBackgroundMic;
  bool get allowBackgroundLocation => _allowBackgroundLocation;
  int get syncedBuiltinCatalogVersion => _syncedBuiltinCatalogVersion;
  int get syncedPersonaVersion => _syncedPersonaVersion;
  Set<String> get dismissedBuiltinSkillIds =>
      Set.unmodifiable(_dismissedBuiltinSkillIds);

  @visibleForTesting
  void configureForTest({
    bool allowBackgroundCamera = true,
    bool allowBackgroundMic = true,
    bool allowBackgroundLocation = true,
    int syncedBuiltinCatalogVersion = 0,
    int syncedPersonaVersion = 0,
    Set<String> dismissedBuiltinSkillIds = const {},
    bool skipDiskIo = true,
  }) {
    _allowBackgroundCamera = allowBackgroundCamera;
    _allowBackgroundMic = allowBackgroundMic;
    _allowBackgroundLocation = allowBackgroundLocation;
    _syncedBuiltinCatalogVersion = syncedBuiltinCatalogVersion;
    _syncedPersonaVersion = syncedPersonaVersion;
    _dismissedBuiltinSkillIds = Set<String>.from(dismissedBuiltinSkillIds);
    _skipDiskIoForTest = skipDiskIo;
    _loaded = true;
    settingsChangedNotifier.value++;
  }

  Future<void> init() async {
    if (_loaded) return;
    if (!_skipDiskIoForTest) {
      try {
        final prefs = await SharedPreferences.getInstance();
        _allowBackgroundCamera = prefs.getBool(_keyBgCamera) ?? true;
        _allowBackgroundMic = prefs.getBool(_keyBgMic) ?? true;
        _allowBackgroundLocation = prefs.getBool(_keyBgLocation) ?? true;
        _syncedBuiltinCatalogVersion =
            prefs.getInt(_keyBuiltinCatalogVersion) ?? 0;
        _syncedPersonaVersion = prefs.getInt(_keyPersonaSyncVersion) ?? 0;
        _dismissedBuiltinSkillIds =
            (prefs.getStringList(_keyDismissedBuiltins) ?? const <String>[])
                .toSet();
      } catch (_) {}
    }
    _loaded = true;
  }

  Future<void> setAllowBackgroundCamera(bool enabled) async {
    _allowBackgroundCamera = enabled;
    if (!_skipDiskIoForTest) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_keyBgCamera, enabled);
      } catch (_) {}
    }
    settingsChangedNotifier.value++;
  }

  Future<void> setAllowBackgroundMic(bool enabled) async {
    _allowBackgroundMic = enabled;
    if (!_skipDiskIoForTest) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_keyBgMic, enabled);
      } catch (_) {}
    }
    settingsChangedNotifier.value++;
  }

  Future<void> setAllowBackgroundLocation(bool enabled) async {
    _allowBackgroundLocation = enabled;
    if (!_skipDiskIoForTest) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_keyBgLocation, enabled);
      } catch (_) {}
    }
    settingsChangedNotifier.value++;
  }

  Future<void> setSyncedBuiltinCatalogVersion(int version) async {
    _syncedBuiltinCatalogVersion = version;
    if (!_skipDiskIoForTest) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_keyBuiltinCatalogVersion, version);
      } catch (_) {}
    }
  }

  Future<void> setSyncedPersonaVersion(int version) async {
    _syncedPersonaVersion = version;
    if (!_skipDiskIoForTest) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_keyPersonaSyncVersion, version);
      } catch (_) {}
    }
  }

  Future<void> markBuiltinSkillDismissed(String skillId) async {
    if (skillId.trim().isEmpty) return;
    if (_dismissedBuiltinSkillIds.add(skillId.trim())) {
      if (!_skipDiskIoForTest) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setStringList(
            _keyDismissedBuiltins,
            _dismissedBuiltinSkillIds.toList(),
          );
        } catch (_) {}
      }
    }
  }

  Future<void> clearDismissedBuiltinSkills() async {
    _dismissedBuiltinSkillIds.clear();
    if (!_skipDiskIoForTest) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList(_keyDismissedBuiltins, const <String>[]);
      } catch (_) {}
    }
  }
}
