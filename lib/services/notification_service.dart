import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _notificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  bool? _notificationsAllowed;
  int _nextNotificationId = 1000;

  /// Optional callback invoked when the user taps a notification carrying a
  /// payload (e.g. `'hitl:<reqId>'`).
  void Function(String? payload)? onNotificationTap;

  Future<void> init() async {
    if (_initialized) return;

    try {
      const AndroidInitializationSettings initializationSettingsAndroid =
          AndroidInitializationSettings('@mipmap/ic_launcher');

      const InitializationSettings initializationSettings =
          InitializationSettings(android: initializationSettingsAndroid);

      await _notificationsPlugin.initialize(
        initializationSettings,
        onDidReceiveNotificationResponse: (NotificationResponse details) {
          onNotificationTap?.call(details.payload);
        },
      );
      _initialized = true;
    } catch (_) {
      // Safe no-op in headless tests or isolates without plugin bindings.
    }
  }

  Future<bool> requestPermission() async {
    if (!_initialized) await init();
    if (!_initialized) return false;
    if (_notificationsAllowed != null) return _notificationsAllowed!;

    try {
      final android = _notificationsPlugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final enabled = await android?.areNotificationsEnabled();
      if (enabled == true) {
        _notificationsAllowed = true;
        return true;
      }
      final granted = await android?.requestNotificationsPermission();
      _notificationsAllowed = granted ?? enabled ?? true;
      return _notificationsAllowed!;
    } catch (_) {
      return false;
    }
  }

  Future<void> showTaskCompleteNotification(String title, String body) async {
    try {
      if (!_initialized) await init();
      if (!_initialized || !await requestPermission()) return;

      final AndroidNotificationDetails androidPlatformChannelSpecifics =
          AndroidNotificationDetails(
            'task_completion_channel',
            'Task Completions',
            channelDescription: 'Notifications for when a task completes',
            importance: Importance.max,
            priority: Priority.high,
            playSound: true,
            enableVibration: true,
            category: AndroidNotificationCategory.status,
            styleInformation: BigTextStyleInformation(body),
          );

      final NotificationDetails platformChannelSpecifics = NotificationDetails(
        android: androidPlatformChannelSpecifics,
      );

      await _notificationsPlugin.show(
        _nextNotificationId++,
        title,
        body,
        platformChannelSpecifics,
      );
    } catch (_) {
      // Non-fatal if notification delivery is unavailable.
    }
  }

  /// Posts a high-priority actionable notification when an in-app HITL prompt
  /// or update is triggered while another app may be open.
  Future<void> showHitlPromptNotification({
    required String title,
    required String body,
    String? payload,
  }) async {
    try {
      if (!_initialized) await init();
      if (!_initialized || !await requestPermission()) return;

      final AndroidNotificationDetails androidDetails =
          AndroidNotificationDetails(
            'agent_hitl_channel',
            'Agent Prompts & Updates',
            channelDescription:
                'Alerts when PrivateAgent needs your input or shares an update',
            importance: Importance.max,
            priority: Priority.max,
            playSound: true,
            enableVibration: true,
            category: AndroidNotificationCategory.message,
            styleInformation: BigTextStyleInformation(body),
          );

      await _notificationsPlugin.show(
        _nextNotificationId++,
        title,
        body,
        NotificationDetails(android: androidDetails),
        payload: payload,
      );
    } catch (_) {
      // Non-fatal in headless tests or when notification delivery is unavailable.
    }
  }
}
