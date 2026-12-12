import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Typed Dart bridge over `MethodChannel('com.privateagent/device_tools')`
/// for Scoped Storage/SAF files, Camera2, hardware sensors, and comms queries.
class DeviceToolsService {
  static final DeviceToolsService _instance = DeviceToolsService._internal();
  factory DeviceToolsService() => _instance;
  DeviceToolsService._internal();

  static const MethodChannel _channel =
      MethodChannel('com.privateagent/device_tools');

  Future<dynamic> Function(String method, Map<String, dynamic> args)?
      _testHandler;

  @visibleForTesting
  void configureForTest({
    Future<dynamic> Function(String method, Map<String, dynamic> args)? handler,
  }) {
    _testHandler = handler;
  }

  Future<dynamic> _invoke(
    String method, [
    Map<String, dynamic> args = const {},
    Duration timeout = const Duration(seconds: 20),
  ]) async {
    final mock = _testHandler;
    if (mock != null) {
      return await mock(method, args);
    }
    if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) {
      return await _channel.invokeMethod<dynamic>(method, args);
    }
    return await _channel.invokeMethod<dynamic>(method, args).timeout(timeout);
  }

  Future<Map<String, dynamic>> _invokeMap(
    String method, [
    Map<String, dynamic> args = const {},
    Duration timeout = const Duration(seconds: 20),
  ]) async {
    try {
      final res = await _invoke(method, args, timeout);
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
      return {'success': false, 'error': 'Unexpected native response for $method.'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  // ─── Scoped Storage + SAF File System ─────────────────────────────────

  Future<Map<String, dynamic>> listFiles({
    String root = 'all',
    String path = '',
    String query = '',
    int limit = 25,
  }) {
    return _invokeMap('listFiles', {
      'root': root,
      'path': path,
      'query': query,
      'limit': limit,
    });
  }

  Future<Map<String, dynamic>> fileExists(String path) {
    return _invokeMap('fileExists', {'path': path});
  }

  Future<Map<String, dynamic>> readFile(
    String path, {
    int maxChars = 12000,
    int offset = 0,
  }) {
    return _invokeMap('readFile', {
      'path': path,
      'maxChars': maxChars,
      'offset': offset,
    });
  }

  Future<Map<String, dynamic>> writeFile(
    String path,
    String content, {
    String mode = 'overwrite',
    String? mimeType,
  }) {
    return _invokeMap('writeFile', {
      'path': path,
      'content': content,
      'mode': mode,
      if (mimeType != null) 'mimeType': mimeType,
    });
  }

  Future<Map<String, dynamic>> deleteFile(String path) {
    return _invokeMap('deleteFile', {'path': path});
  }

  Future<List<Map<String, dynamic>>> queryDeviceMedia({
    String mediaType = 'any',
    String? query,
    int limit = 8,
  }) async {
    try {
      final res = await _invoke('queryDeviceMedia', {
        'mediaType': mediaType,
        if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
        'limit': limit,
      });
      if (res is List) {
        return res
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<String?> copyMediaToCache(
    String uriOrPath, {
    String? fileName,
  }) async {
    try {
      final res = await _invoke(
        'copyMediaToCache',
        {
          'uriOrPath': uriOrPath,
          if (fileName != null && fileName.trim().isNotEmpty)
            'fileName': fileName.trim(),
        },
        const Duration(seconds: 25),
      );
      return res?.toString();
    } catch (_) {
      return null;
    }
  }

  Future<bool> openFileWithSystem(String path) async {
    try {
      final res = await _invoke('openFileWithSystem', {'path': path});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> addSafFolder() async {
    try {
      final res = await _invoke(
        'addSafFolder',
        const {},
        const Duration(minutes: 2),
      );
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
    } catch (_) {}
    return null;
  }

  Future<List<Map<String, dynamic>>> getSafFolders() async {
    try {
      final res = await _invoke('getSafFolders');
      if (res is List) {
        return res
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<bool> removeSafFolder(String idOrAlias) async {
    try {
      final res = await _invoke('removeSafFolder', {'idOrAlias': idOrAlias});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  // ─── Camera, Audio & Torch Hardware ───────────────────────────────────

  Future<Map<String, dynamic>> takePhoto({
    String lens = 'back',
    String flash = 'auto',
    int quality = 90,
    bool allowBackgroundFallback = true,
  }) {
    return _invokeMap(
      'takePhoto',
      {
        'lens': lens,
        'flash': flash,
        'quality': quality,
        'allowBackgroundFallback': allowBackgroundFallback,
      },
      const Duration(seconds: 20),
    );
  }

  Future<Map<String, dynamic>> recordAudio({
    int durationSeconds = 10,
    bool allowBackgroundFallback = true,
  }) {
    final clamped = durationSeconds.clamp(1, 120);
    return _invokeMap(
      'recordAudio',
      {
        'durationSeconds': clamped,
        'allowBackgroundFallback': allowBackgroundFallback,
      },
      Duration(seconds: clamped + 15),
    );
  }

  Future<bool> stopAudioRecording() async {
    try {
      final res = await _invoke('stopAudioRecording');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> toggleFlashlight({String state = 'toggle'}) {
    return _invokeMap('toggleFlashlight', {'state': state});
  }

  // ─── Device Telemetry, Location, Clipboard & Controls ─────────────────

  Future<Map<String, dynamic>> getDeviceStatus() {
    return _invokeMap('getDeviceStatus');
  }

  Future<Map<String, dynamic>> getLocation({
    String accuracy = 'high',
    bool includeAddress = true,
  }) {
    return _invokeMap(
      'getLocation',
      {'accuracy': accuracy, 'includeAddress': includeAddress},
      const Duration(seconds: 15),
    );
  }

  Future<Map<String, dynamic>> clipboardRead() {
    return _invokeMap('clipboardRead');
  }

  Future<Map<String, dynamic>> clipboardWrite(String text) {
    return _invokeMap('clipboardWrite', {'text': text});
  }

  Future<Map<String, dynamic>> setRingerMode(String mode) {
    return _invokeMap('setRingerMode', {'mode': mode});
  }

  Future<Map<String, dynamic>> setDnd(bool enabled) {
    return _invokeMap('setDnd', {'enabled': enabled});
  }

  Future<bool> isNotificationPolicyAccessGranted() async {
    try {
      final res = await _invoke('isNotificationPolicyAccessGranted');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openNotificationPolicySettings() async {
    try {
      final res = await _invoke('openNotificationPolicySettings');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openWifiPanel() async {
    try {
      final res = await _invoke('openWifiPanel');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openBluetoothSettings() async {
    try {
      final res = await _invoke('openBluetoothSettings');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  // ─── Personal Info & OS Queries ───────────────────────────────────────

  Future<Map<String, dynamic>> readNotifications({
    String? packageName,
    bool activeOnly = true,
    int limit = 15,
  }) {
    return _invokeMap('readNotifications', {
      if (packageName != null && packageName.trim().isNotEmpty)
        'packageName': packageName.trim(),
      'activeOnly': activeOnly,
      'limit': limit,
    });
  }

  Future<Map<String, dynamic>> readSms({
    String? query,
    int limit = 10,
  }) {
    return _invokeMap('readSms', {
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      'limit': limit,
    });
  }

  Future<Map<String, dynamic>> readCallLog({
    String? query,
    String type = 'all',
    int limit = 10,
  }) {
    return _invokeMap('readCallLog', {
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      'type': type,
      'limit': limit,
    });
  }
}
