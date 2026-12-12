import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:developer' as developer;
import '../config/flavor_config.dart';
import 'trigger_registry.dart';

/// Runtime application version and package identity resolved from Android.
class AppVersionInfo {
  static const String defaultVersionName = '1.1.0';
  static const String defaultBuildNumber = '2033';

  final String versionName;
  final String buildNumber;
  final String packageName;

  const AppVersionInfo({
    required this.versionName,
    required this.buildNumber,
    required this.packageName,
  });

  factory AppVersionInfo.fallback() => AppVersionInfo(
        versionName: defaultVersionName,
        buildNumber: defaultBuildNumber,
        packageName: FlavorConfig.packageName,
      );

  String get formattedVersion =>
      buildNumber.isNotEmpty ? 'v$versionName ($buildNumber)' : 'v$versionName';
}

/// Dart bridge to the native AccessibilityService.
/// Provides screen reading, UI element interaction, and gesture control.
class ScreenAutomationService {
  static const _channel = MethodChannel('com.privateagent/accessibility');
  static const _channelTimeout = Duration(seconds: 3);

  static Future<T?> _invoke<T>(String method, [Map<String, Object?>? arguments]) {
    return _channel
        .invokeMethod<T>(method, arguments)
        .timeout(_channelTimeout, onTimeout: () {
      throw TimeoutException(
        'Accessibility channel did not reply to $method within '
        '${_channelTimeout.inSeconds}s',
      );
    });
  }

  /// Verifies that this Flutter engine owns a responsive native channel.
  Future<bool> waitUntilReady() async {
    try {
      return await _invoke<bool>('ping') ?? false;
    } catch (e) {
      developer.log('Accessibility channel readiness check failed: $e',
          name: 'PrivateAgent');
      return false;
    }
  }

  /// Log a message to Android's native Log system
  static Future<void> logToNative(String message) async {
    try {
      await _invoke<bool>('logToNative', {'message': message});
    } catch (_) {}
  }

  /// Check if the accessibility service is running
  Future<bool> isServiceRunning() async {
    await logToNative("[ScreenAutomationService] isServiceRunning() CALLED");
    try {
      await logToNative("[ScreenAutomationService] invoking method isServiceRunning...");
      final result = await _invoke<bool>('isServiceRunning') ?? false;
      await logToNative("[ScreenAutomationService] isServiceRunning result = $result");
      return result;
    } catch (e) {
      await logToNative("[ScreenAutomationService] isServiceRunning ERROR = $e");
      return false;
    }
  }

  /// Open Android accessibility settings so user can enable the service
  Future<void> openAccessibilitySettings() async {
    await _channel.invokeMethod('openAccessibilitySettings');
  }

  /// Dump the current screen — returns a list of UI elements
  /// Each element has: text, contentDescription, className, isClickable,
  /// isEditable, isScrollable, bounds, index, depth
  Future<List<Map<String, dynamic>>> dumpScreen() async {
    try {
      final result = await _channel.invokeMethod<List>('dumpScreen');
      if (result == null) return [];
      return result.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (e) {
      return [];
    }
  }

  /// Take a screenshot and return it as a Base64 encoded string.
  /// Note: Requires Android 11 (API 30) or higher.
  Future<String?> takeScreenshot() async {
    try {
      final result = await _channel.invokeMethod<String>('takeScreenshot');
      return result;
    } catch (e) {
      return null;
    }
  }

  /// Get a simplified text description of the current screen for the LLM
  Future<String> getScreenDescription() async {
    final nodes = await dumpScreen();
    if (nodes.isEmpty) {
      return 'Could not read screen. Make sure accessibility service is enabled.';
    }

    final buffer = StringBuffer();
    final pkg = await getCurrentPackage();
    if (pkg != null) {
      buffer.writeln('Current app: $pkg');
    }
    buffer.writeln('Screen elements:');

    int count = 0;
    // Limit removed as requested by user. Kotlin now filters invisibles, so this is safe.

    for (final node in nodes) {
      final index = node['index'];
      final text = node['text'] ?? '';
      final desc = node['contentDescription'] ?? '';
      final className = node['className'] ?? '';
      final isClickable = node['isClickable'] == true;
      final isEditable = node['isEditable'] == true;
      final isScrollable = node['isScrollable'] == true;

      String displayText = text.isNotEmpty ? text : desc;
      if (displayText.isEmpty && !isClickable && !isEditable && !isScrollable) {
        continue; // Skip empty non-interactive nodes
      }

      // Truncate very long text to save tokens
      if (displayText.length > 200) {
        displayText = '${displayText.substring(0, 200)}...';
      }

      final tags = <String>[];
      if (isClickable) tags.add('clickable');
      if (isEditable) tags.add('editable');
      if (isScrollable) tags.add('scrollable');

      final label = displayText.isNotEmpty ? '"$displayText"' : '(no text)';
      final type = className.isNotEmpty ? '[$className]' : '';
      final tagStr = tags.isNotEmpty ? '{${tags.join(", ")}}' : '';
      
      String boundsStr = '';
      if (node['bounds'] != null) {
        final b = node['bounds'];
        final centerX = (b['left'] + b['right']) / 2;
        final centerY = (b['top'] + b['bottom']) / 2;
        boundsStr = ' bounds:[${b['left']},${b['top']},${b['right']},${b['bottom']}] center:(${centerX.round()},${centerY.round()})';
      }

      buffer.writeln('  [$index] $type $label $tagStr$boundsStr');
      count++;
    }

    return buffer.toString();
  }

  /// Get a highly compressed text description of the screen for the LLM
  Future<String> getCompressedScreenDescription(String task) async {
    final nodes = await dumpScreen();
    if (nodes.isEmpty) {
      return 'Could not read screen. Make sure accessibility service is enabled.';
    }

    final buffer = StringBuffer();
    final pkg = await getCurrentPackage();
    if (pkg != null) {
      buffer.writeln('APP: $pkg');
    }
    
    // Extract task keywords for highlighting
    final stopWords = {'to', 'and', 'the', 'a', 'in', 'of', 'for', 'on', 'with', 'at', 'by', 'from', 'go', 'turn', 'open'};
    final keywords = task.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\s]'), '').split(RegExp(r'\s+')).where((w) => w.isNotEmpty && !stopWords.contains(w)).toList();

    for (final node in nodes) {
      final index = node['index'];
      final text = node['text'] ?? '';
      final desc = node['contentDescription'] ?? '';
      final className = node['className'] ?? '';
      final isClickable = node['isClickable'] == true;
      final isEditable = node['isEditable'] == true;
      final isScrollable = node['isScrollable'] == true;

      String displayText = text.isNotEmpty ? text : desc;
      final lowerText = displayText.toLowerCase();
      
      // Skip status bar items and internal controls
      if (lowerText.contains('battery') || 
          lowerText.contains('percent') ||
          lowerText.contains('do not disturb') ||
          lowerText.contains('three bars') ||
          lowerText == '🛑 stop macro' ||
          lowerText == 'stop macro' ||
          RegExp(r'^\d{1,2}:\d{2}$').hasMatch(lowerText)) { // time
        continue;
      }

      if (displayText.isEmpty && !isClickable && !isEditable && !isScrollable) {
        continue; // Skip empty non-interactive nodes
      }

      // Truncate very long text to save tokens
      if (displayText.length > 50) {
        displayText = '${displayText.substring(0, 50)}...';
      }

      final tags = <String>[];
      if (isClickable) tags.add('tap');
      if (isEditable) tags.add('edit');
      if (isScrollable) tags.add('scroll');

      // Simplify type
      String type = className.split('.').last;
      if (type == 'TextView') type = 'text';
      else if (type == 'Button') type = 'btn';
      else if (type == 'Switch') type = 'toggle';
      else if (type == 'ImageView') type = 'img';
      else if (type == 'EditText') type = 'input';
      else if (type == 'FrameLayout' || type == 'LinearLayout') type = 'view';
      else type = type.toLowerCase();

      final label = displayText.isNotEmpty ? '"$displayText"' : '';
      final tagStr = tags.isNotEmpty ? '[${tags.join(",")}]' : '';
      
      // Highlight if matches task
      bool isTarget = false;
      if (displayText.isNotEmpty) {
        for (var kw in keywords) {
          if (lowerText.contains(kw)) {
            isTarget = true;
            break;
          }
        }
      }
      
      final targetMark = isTarget ? '*' : '';

      String boundsStr = '';
      if (node['bounds'] != null) {
        final b = node['bounds'];
        final centerX = (b['left'] + b['right']) / 2;
        final centerY = (b['top'] + b['bottom']) / 2;
        boundsStr = ' center:(${centerX.round()},${centerY.round()})';
      }

      buffer.writeln('[$index]$targetMark $type $label $tagStr$boundsStr'.trim().replaceAll(RegExp(r'\s+'), ' '));
    }

    final screenString = buffer.toString();
    developer.log('Screen Dump Extracted:\n$screenString', name: 'ScreenAutomation');
    return screenString;
  }

  /// Click an element by its visible text
  Future<bool> clickByText(String text) async {
    try {
      return await _channel.invokeMethod<bool>('clickByText', {'text': text}) ??
          false;
    } catch (e) {
      return false;
    }
  }

  /// Click at specific screen coordinates
  Future<bool> clickAt(double x, double y) async {
    try {
      return await _channel
              .invokeMethod<bool>('clickAt', {'x': x, 'y': y}) ??
          false;
    } catch (e) {
      return false;
    }
  }

  /// Type text into an editable field
  Future<bool> typeText(String text, {String? fieldHint}) async {
    try {
      return await _channel.invokeMethod<bool>(
              'typeText', {'text': text, 'fieldHint': fieldHint}) ??
          false;
    } catch (e) {
      return false;
    }
  }

  /// Press the Enter/Search key on the keyboard
  Future<bool> pressEnter() async {
    try {
      return await _channel.invokeMethod<bool>('pressEnter') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Scroll in a direction ("down", "up")
  Future<bool> scroll(String direction, {String? target}) async {
    try {
      return await _channel.invokeMethod<bool>(
              'scroll', {'direction': direction, 'target': target}) ??
          false;
    } catch (e) {
      return false;
    }
  }

  /// Swipe from one point to another
  Future<bool> swipe(
      double startX, double startY, double endX, double endY) async {
    try {
      return await _channel.invokeMethod<bool>('swipe', {
            'startX': startX,
            'startY': startY,
            'endX': endX,
            'endY': endY,
          }) ??
          false;
    } catch (e) {
      return false;
    }
  }

  /// Press the back button
  Future<bool> pressBack() async {
    try {
      return await _channel.invokeMethod<bool>('pressBack') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Press the home button
  Future<bool> pressHome() async {
    try {
      return await _channel.invokeMethod<bool>('pressHome') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Show a native Android Toast message
  Future<void> showToast(String message) async {
    try {
      await _channel.invokeMethod('showToast', {'message': message});
    } catch (e) {
      // ignore
    }
  }

  /// Open notifications panel
  Future<bool> openNotifications() async {
    try {
      return await _channel.invokeMethod<bool>('openNotifications') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Get current foreground app package name
  Future<String?> getCurrentPackage() async {
    try {
      return await _channel.invokeMethod<String>('getCurrentPackage');
    } catch (e) {
      return null;
    }
  }

  /// Lock device screen (requires Android 9+)
  Future<bool> lockScreen() async {
    try {
      return await _channel.invokeMethod<bool>('lockScreen') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Check if device Keyguard (lockscreen) is currently engaged
  Future<bool> isKeyguardLocked() async {
    try {
      return await _invoke<bool>('isKeyguardLocked') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Check if the display is currently turned on/interactive
  Future<bool> isScreenInteractive() async {
    try {
      return await _invoke<bool>('isScreenInteractive') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Check if the user has touched or scrolled the screen recently
  Future<bool> isUserInteracting({int windowMs = 30000}) async {
    try {
      return await _invoke<bool>(
              'isUserInteracting', {'windowMs': windowMs}) ??
          false;
    } catch (e) {
      return false;
    }
  }

  /// Turn on the screen from sleep
  Future<bool> wakeScreen() async {
    try {
      return await _invoke<bool>('wakeScreen') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Opens native document picker to select a JSON file from device storage or SD card.
  /// Returns the file content as a String, or null if cancelled.
  Future<String?> pickJsonFile() async {
    try {
      final content = await _channel.invokeMethod<String>('pickJsonFile');
      return content;
    } catch (e) {
      developer.log('Failed to pick JSON file: $e', name: 'PrivateAgent');
      return null;
    }
  }

  /// Saves a JSON file to the device's public Downloads directory via MediaStore.
  /// Returns the relative or absolute saved file path.
  Future<String?> saveJsonFileToDownloads(String fileName, String content) async {
    try {
      final savedPath = await _channel.invokeMethod<String>('saveJsonFileToDownloads', {
        'fileName': fileName,
        'content': content,
      });
      return savedPath;
    } catch (e) {
      developer.log('Failed to save JSON file to Downloads: $e', name: 'PrivateAgent');
      return null;
    }
  }

  /// Start persistent 24/7 background listener service
  Future<bool> startBackgroundService({
    String? status,
    String? botToken,
    bool? telegramEnabled,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('startBackgroundService', {
        if (status != null) 'status': status,
        if (botToken != null) 'botToken': botToken,
        if (telegramEnabled != null) 'telegramEnabled': telegramEnabled,
      }) ?? false;
    } catch (e) {
      developer.log('Failed to start background service: $e', name: 'PrivateAgent');
      return false;
    }
  }

  /// Stop persistent 24/7 background listener service
  Future<bool> stopBackgroundService() async {
    try {
      return await _channel.invokeMethod<bool>('stopBackgroundService') ?? false;
    } catch (e) {
      developer.log('Failed to stop background service: $e', name: 'PrivateAgent');
      return false;
    }
  }

  /// Check if the persistent background listener service is active
  Future<bool> isBackgroundServiceRunning() async {
    try {
      return await _channel.invokeMethod<bool>('isBackgroundServiceRunning') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Request exemption from Android battery optimizations (Doze mode)
  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      return await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations') ?? false;
    } catch (e) {
      developer.log('Failed to request battery optimization ignore: $e', name: 'PrivateAgent');
      return false;
    }
  }

  /// Check if the app is currently exempt from battery optimizations
  Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      return await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Notify native Android layer that Dart MethodCallHandler is registered and ready
  Future<bool> markDartReady() async {
    try {
      return await _invoke<bool>('markDartReady') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Query any routine ID that triggered activity launch while locked/backgrounded
  Future<String?> getPendingRoutine() async {
    try {
      return await _invoke<String>('getPendingRoutine');
    } catch (e) {
      return null;
    }
  }

  /// Drain all pending routine triggers queued before Dart became ready
  Future<List<String>> getPendingRoutines() async {
    try {
      final list = await _invoke<List>('getPendingRoutines');
      if (list == null) return [];
      return list.map((e) => e.toString()).toList();
    } catch (e) {
      return [];
    }
  }

  /// Drain pending routine triggers including preserved postponed trigger metadata.
  Future<List<Map<String, dynamic>>> getPendingRoutineTriggers() async {
    try {
      final list = await _invoke<List>('getPendingRoutineTriggers');
      if (list == null) return [];
      return list
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (e) {
      return [];
    }
  }

  /// Drain all pending native trigger events queued while Dart engine was booting.
  Future<List<Map<String, dynamic>>> getPendingTriggerEvents() async {
    try {
      final list = await _invoke<List>('getPendingTriggerEvents');
      if (list == null) return [];
      return list
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (e) {
      return [];
    }
  }

  /// Sync active routine trigger index to native Android listeners & receivers.
  Future<bool> syncTriggerIndex(Map<String, dynamic> index) async {
    try {
      return await _invoke<bool>('syncTriggerIndex', {'index': index}) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Schedule a native exact/inexact routine alarm, optionally carrying postponed trigger context.
  Future<bool> scheduleRoutineAlarm({
    required String routineId,
    required int delaySeconds,
    String? triggerId,
    String? triggerType,
    String? triggerPayloadJson,
  }) async {
    try {
      return await _invoke<bool>('scheduleRoutineAlarm', {
        'routineId': routineId,
        'delaySeconds': delaySeconds,
        if (triggerId != null) 'triggerId': triggerId,
        if (triggerType != null) 'triggerType': triggerType,
        if (triggerPayloadJson != null)
          'triggerPayloadJson': triggerPayloadJson,
      }) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Cancel scheduled alarms for [routineId] (or a specific [triggerId]).
  Future<bool> cancelRoutineAlarm(String routineId, {String? triggerId}) async {
    try {
      return await _invoke<bool>('cancelRoutineAlarm', {
        'routineId': routineId,
        if (triggerId != null) 'triggerId': triggerId,
      }) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Check whether PrivateAgent's NotificationListenerService is enabled in Android settings.
  Future<bool> isNotificationAccessEnabled() async {
    try {
      return await _invoke<bool>('isNotificationAccessEnabled') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Open Android's Notification Listener Settings screen.
  Future<bool> openNotificationAccessSettings() async {
    try {
      return await _invoke<bool>('openNotificationAccessSettings') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Check Android runtime permissions by exact manifest permission string.
  Future<Map<String, bool>> checkNativePermissions(
    List<String> permissions,
  ) async {
    try {
      final res = await _invoke<Map>('checkNativePermissions', {
        'permissions': permissions,
      });
      if (res == null) return const {};
      return res.map((k, v) => MapEntry(k.toString(), v == true));
    } catch (e) {
      return const {};
    }
  }

  /// Request Android runtime permissions via native ActivityCompat dialog.
  Future<Map<String, bool>> requestNativePermissions(
    List<String> permissions,
  ) async {
    try {
      final res = await _channel
          .invokeMapMethod<String, dynamic>(
            'requestNativePermissions',
            {'permissions': permissions},
          )
          .timeout(const Duration(seconds: 30));
      if (res == null) return const {};
      return res.map((k, v) => MapEntry(k.toString(), v == true));
    } catch (e) {
      return const {};
    }
  }

  static const Map<TriggerPermissionType, String> _runtimePermNameMap = {
    TriggerPermissionType.receiveSms: 'android.permission.RECEIVE_SMS',
    TriggerPermissionType.readPhoneState: 'android.permission.READ_PHONE_STATE',
    TriggerPermissionType.readCallLog: 'android.permission.READ_CALL_LOG',
    TriggerPermissionType.contacts: 'android.permission.READ_CONTACTS',
  };

  /// Checks grant status for a set of [TriggerPermissionType] values.
  Future<Map<TriggerPermissionType, bool>> checkTriggerPermissions(
    Iterable<TriggerPermissionType> types,
  ) async {
    final result = <TriggerPermissionType, bool>{};
    final runtimePerms = <String>[];
    for (final t in types) {
      if (t == TriggerPermissionType.exactAlarm) {
        result[t] = await canScheduleExactAlarms();
      } else if (t == TriggerPermissionType.notificationAccess) {
        result[t] = await isNotificationAccessEnabled();
      } else if (_runtimePermNameMap.containsKey(t)) {
        runtimePerms.add(_runtimePermNameMap[t]!);
      }
    }
    if (runtimePerms.isNotEmpty) {
      final statuses = await checkNativePermissions(runtimePerms);
      for (final entry in _runtimePermNameMap.entries) {
        if (types.contains(entry.key)) {
          result[entry.key] = statuses[entry.value] ?? false;
        }
      }
    }
    return result;
  }

  /// Requests or opens system settings for a given [TriggerPermissionType].
  Future<void> requestTriggerPermission(TriggerPermissionType type) async {
    if (type == TriggerPermissionType.exactAlarm) {
      await requestExactAlarmPermission();
    } else if (type == TriggerPermissionType.notificationAccess) {
      await openNotificationAccessSettings();
    } else {
      final perm = _runtimePermNameMap[type];
      if (perm != null) {
        await requestNativePermissions([perm]);
      }
    }
  }

  /// Query any telegram message that triggered activity launch while locked/backgrounded
  Future<Map<String, String>?> getPendingTelegramMessage() async {
    try {
      final res = await _channel
          .invokeMapMethod<String, String>('getPendingTelegramMessage')
          .timeout(_channelTimeout);
      return res;
    } catch (e) {
      return null;
    }
  }

  /// Drain all pending Telegram messages queued before Dart became ready
  Future<List<Map<String, String>>> getPendingTelegramMessages() async {
    try {
      final res = await _invoke<List>('getPendingTelegramMessages');
      if (res == null) return [];
      return res
          .whereType<Map>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')))
          .toList();
    } catch (e) {
      return [];
    }
  }

  /// Drain all pending Telegram inline-keyboard callback queries queued before Dart became ready
  Future<List<Map<String, String>>> getPendingTelegramCallbacks() async {
    try {
      final res = await _invoke<List>('getPendingTelegramCallbacks');
      if (res == null) return [];
      return res
          .whereType<Map>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v?.toString() ?? '')))
          .toList();
    } catch (e) {
      return [];
    }
  }

  /// Drain any emergency stop request recorded natively while Dart channel was detached
  Future<({bool requested, bool clearQueue})> consumePendingStop() async {
    try {
      final res = await _invoke<Map>('consumePendingStop');
      if (res == null) return (requested: false, clearQueue: false);
      return (
        requested: res['requested'] == true,
        clearQueue: res['clearQueue'] == true,
      );
    } catch (e) {
      return (requested: false, clearQueue: false);
    }
  }

  /// Query local device media (photos, videos, documents) via Android MediaStore
  Future<List<Map<String, dynamic>>> queryDeviceMedia({
    String mediaType = 'any',
    String? query,
    int limit = 8,
  }) async {
    try {
      final res = await _channel.invokeMethod<List>('queryDeviceMedia', {
        'mediaType': mediaType,
        if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
        'limit': limit,
      }).timeout(const Duration(seconds: 10));
      if (res == null) return [];
      return res
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (e) {
      developer.log('Failed to query device media: $e', name: 'PrivateAgent');
      return [];
    }
  }

  /// Copies a content:// URI or file path into app cache (enforces 50MB limit)
  Future<String?> copyMediaToCache(
    String uriOrPath, {
    String? fileName,
  }) async {
    try {
      return await _channel.invokeMethod<String>('copyMediaToCache', {
        'uriOrPath': uriOrPath,
        if (fileName != null && fileName.trim().isNotEmpty)
          'fileName': fileName.trim(),
      }).timeout(const Duration(seconds: 20));
    } catch (e) {
      developer.log('Failed to copy media to cache: $e', name: 'PrivateAgent');
      return null;
    }
  }

  /// Signal native service to reload Telegram poller configuration
  Future<bool> reloadTelegramPoller({
    String? botToken,
    bool? telegramEnabled,
  }) async {
    try {
      return await _invoke<bool>('reloadTelegramPoller', {
        if (botToken != null) 'botToken': botToken,
        if (telegramEnabled != null) 'telegramEnabled': telegramEnabled,
      }) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Move task to background without destroying the activity
  Future<bool> moveTaskToBack() async {
    try {
      return await _invoke<bool>('moveTaskToBack') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Bring PrivateAgent's MainActivity to the foreground (e.g. for in-app HITL prompts)
  Future<bool> bringAppToForeground() async {
    try {
      return await _invoke<bool>('bringAppToForeground') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Enable or disable FLAG_KEEP_SCREEN_ON on MainActivity during active execution
  Future<bool> setKeepScreenOn(bool enabled) async {
    try {
      return await _invoke<bool>('setKeepScreenOn', {'enabled': enabled}) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Enable or disable setShowWhenLocked so lockscreen UI can be uncovered when swiping/unlocking
  Future<bool> setShowWhenLocked(bool enabled) async {
    try {
      return await _invoke<bool>('setShowWhenLocked', {'enabled': enabled}) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Keep screen awake across ALL apps via invisible 1x1 Accessibility Overlay with FLAG_KEEP_SCREEN_ON
  Future<bool> setTaskKeepAwake(bool enabled, {String owner = 'task_executor'}) async {
    try {
      return await _invoke<bool>('setTaskKeepAwake', {
        'enabled': enabled,
        'owner': owner,
      }) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Sync the native draggable floating Stop pill across apps
  Future<bool> updateStopOverlayState({
    required bool visible,
    String? label,
    int queuedCount = 0,
  }) async {
    try {
      return await _invoke<bool>('updateStopOverlay', {
        'visible': visible,
        if (label != null) 'label': label,
        'queuedCount': queuedCount,
      }) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Check if Display Over Other Apps (SYSTEM_ALERT_WINDOW) is granted
  Future<bool> checkOverlayPermission() async {
    try {
      return await _invoke<bool>('checkOverlayPermission') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Open Android system screen to grant Display Over Other Apps permission
  Future<bool> requestOverlayPermission() async {
    try {
      return await _invoke<bool>('requestOverlayPermission') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Check if app can show Full Screen Intents over lockscreen (Android 14+)
  Future<bool> canUseFullScreenIntent() async {
    try {
      return await _invoke<bool>('canUseFullScreenIntent') ?? true;
    } catch (e) {
      return true;
    }
  }

  /// Open Android system settings to allow Full Screen Intents over lockscreen (Android 14+)
  Future<bool> requestFullScreenIntentPermission() async {
    try {
      return await _invoke<bool>('requestFullScreenIntentPermission') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Launch an application by package name directly from native Android context
  Future<bool> launchPackage(String packageName) async {
    try {
      return await _invoke<bool>('launchPackage', {'packageName': packageName}) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Elevate MacroForegroundService into active execution mode (bright wake lock + high-priority notification)
  Future<bool> startExecutionMode(String title) async {
    try {
      return await _invoke<bool>('startRoutineForegroundService', {'title': title}) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Return MacroForegroundService to low-power listener mode after execution
  Future<bool> stopExecutionMode({bool returnToListener = true}) async {
    try {
      return await _invoke<bool>(
        'stopRoutineForegroundService',
        {'returnToListener': returnToListener},
      ) ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Releases the native routine execution wake lock if held.
  Future<bool> releaseWakeLock() async {
    try {
      return await _invoke<bool>('releaseWakeLock') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Request keyguard dismissal from Android system and wait up to 5s for completion
  Future<bool> dismissKeyguard() async {
    try {
      return await _channel
              .invokeMethod<bool>('dismissKeyguard')
              .timeout(const Duration(seconds: 5), onTimeout: () => false) ??
          false;
    } catch (e) {
      return false;
    }
  }

  /// Check if the app is allowed to schedule exact alarms
  Future<bool> canScheduleExactAlarms() async {
    try {
      return await _channel.invokeMethod<bool>('canScheduleExactAlarms') ?? true;
    } catch (e) {
      return true;
    }
  }

  /// Request user permission to schedule exact alarms (Alarms & Reminders)
  Future<bool> requestExactAlarmPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestExactAlarmPermission') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Open application details settings (for OEM autostart / high background power)
  Future<bool> openAppDetailsSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openAppDetailsSettings') ?? false;
    } catch (e) {
      return false;
    }
  }

  /// Fetch installed app versionName, versionCode, and packageName from Android.
  /// Falls back to [AppVersionInfo.fallback] in headless/test environments.
  Future<AppVersionInfo> getAppVersionInfo() async {
    try {
      final result = await _invoke<Map<dynamic, dynamic>>('getAppVersionInfo');
      if (result != null) {
        final versionName = result['versionName']?.toString().trim() ?? '';
        final buildNumber = result['versionCode']?.toString().trim() ?? '';
        final packageName = result['packageName']?.toString().trim() ?? '';
        if (versionName.isNotEmpty) {
          return AppVersionInfo(
            versionName: versionName,
            buildNumber: buildNumber.isNotEmpty
                ? buildNumber
                : AppVersionInfo.defaultBuildNumber,
            packageName:
                packageName.isNotEmpty ? packageName : FlavorConfig.packageName,
          );
        }
      }
    } catch (_) {}
    return AppVersionInfo.fallback();
  }
}
