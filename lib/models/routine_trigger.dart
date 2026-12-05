import '../utils/json_helpers.dart';

/// Shared helper to evaluate whether [now] falls within an optional
/// `[activeHourStart, activeHourEnd)` local hour window, including overnight windows.
bool isHourInActiveWindow(int? startHour, int? endHour, [DateTime? now]) {
  if (startHour == null || endHour == null) return true;
  final hour = (now ?? DateTime.now()).hour;
  if (startHour <= endHour) {
    return hour >= startHour && hour < endHour;
  }
  return hour >= startHour || hour < endHour;
}

/// Policy when an automated routine trigger fires while the user is actively
/// touching or typing on the phone.
enum RoutineActiveUserPolicy {
  postpone5m,
  skip,
  runImmediately;

  static RoutineActiveUserPolicy fromName(dynamic value) {
    final text = JsonHelpers.asOptionalText(value)?.toLowerCase() ?? '';
    switch (text) {
      case 'skip':
        return RoutineActiveUserPolicy.skip;
      case 'runimmediately':
      case 'run_immediately':
        return RoutineActiveUserPolicy.runImmediately;
      case 'postpone5m':
      case 'postpone_5m':
      case 'postpone':
      default:
        return RoutineActiveUserPolicy.postpone5m;
    }
  }

  String get label {
    switch (this) {
      case RoutineActiveUserPolicy.postpone5m:
        return 'Postpone 5m';
      case RoutineActiveUserPolicy.skip:
        return 'Skip Run';
      case RoutineActiveUserPolicy.runImmediately:
        return 'Run Immediately';
    }
  }
}

/// How rapid or concurrent trigger matches interact with [TaskQueueService].
enum TriggerQueuePolicy {
  skipIfQueuedOrRunning,
  allowStack,
  replacePending;

  static TriggerQueuePolicy fromName(dynamic value) {
    final text = JsonHelpers.asOptionalText(value)?.toLowerCase() ?? '';
    switch (text) {
      case 'allowstack':
      case 'allow_stack':
        return TriggerQueuePolicy.allowStack;
      case 'replacepending':
      case 'replace_pending':
        return TriggerQueuePolicy.replacePending;
      case 'skipifqueuedorrunning':
      case 'skip_if_queued_or_running':
      default:
        return TriggerQueuePolicy.skipIfQueuedOrRunning;
    }
  }

  String get label {
    switch (this) {
      case TriggerQueuePolicy.skipIfQueuedOrRunning:
        return 'Skip if Busy/Queued';
      case TriggerQueuePolicy.allowStack:
        return 'Queue All (FIFO)';
      case TriggerQueuePolicy.replacePending:
        return 'Replace Queued';
    }
  }
}

/// Canonical trigger type IDs built into PrivateAgent v1.
class BuiltinTriggerTypes {
  BuiltinTriggerTypes._();

  static const String timeInterval = 'time_interval';
  static const String timeDaily = 'time_daily';
  static const String newNotification = 'new_notification';
  static const String bootCompleted = 'boot_completed';
  static const String incomingCall = 'incoming_call';
  static const String newSms = 'new_sms';

  static bool isTimeTrigger(String type) =>
      type == timeInterval || type == timeDaily;
}

/// Configurable trigger binding attached to an [AutonomousRoutine].
class RoutineTrigger {
  final String id;
  final String type;
  final bool isEnabled;
  final Map<String, dynamic> config;
  final int? activeHourStart;
  final int? activeHourEnd;
  final int cooldownSeconds;
  final TriggerQueuePolicy queuePolicy;

  const RoutineTrigger({
    required this.id,
    required this.type,
    this.isEnabled = true,
    this.config = const {},
    this.activeHourStart,
    this.activeHourEnd,
    this.cooldownSeconds = 0,
    this.queuePolicy = TriggerQueuePolicy.skipIfQueuedOrRunning,
  });

  bool isWithinActiveWindow([DateTime? now]) =>
      isHourInActiveWindow(activeHourStart, activeHourEnd, now);

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'is_enabled': isEnabled,
        'config': Map<String, dynamic>.from(config),
        if (activeHourStart != null) 'active_hour_start': activeHourStart,
        if (activeHourEnd != null) 'active_hour_end': activeHourEnd,
        'cooldown_seconds': cooldownSeconds,
        'queue_policy': queuePolicy.name,
      };

  factory RoutineTrigger.fromJson(Map<String, dynamic> json) {
    final type = JsonHelpers.asOptionalText(json['type']) ??
        BuiltinTriggerTypes.timeInterval;
    final rawConfig = json['config'];
    final config = rawConfig is Map
        ? Map<String, dynamic>.from(rawConfig)
        : <String, dynamic>{};

    return RoutineTrigger(
      id: JsonHelpers.asOptionalText(json['id']) ??
          'trig_${type}_${DateTime.now().microsecondsSinceEpoch}',
      type: type,
      isEnabled: JsonHelpers.asBool(json['is_enabled'], fallback: true),
      config: config,
      activeHourStart: json['active_hour_start'] != null
          ? JsonHelpers.asInt(json['active_hour_start'], fallback: 0)
          : null,
      activeHourEnd: json['active_hour_end'] != null
          ? JsonHelpers.asInt(json['active_hour_end'], fallback: 23)
          : null,
      cooldownSeconds: JsonHelpers.asInt(
        json['cooldown_seconds'],
        fallback: BuiltinTriggerTypes.isTimeTrigger(type) ? 0 : 30,
      ),
      queuePolicy: json['queue_policy'] != null
          ? TriggerQueuePolicy.fromName(json['queue_policy'])
          : (BuiltinTriggerTypes.isTimeTrigger(type)
              ? TriggerQueuePolicy.allowStack
              : TriggerQueuePolicy.skipIfQueuedOrRunning),
    );
  }

  RoutineTrigger copyWith({
    String? id,
    String? type,
    bool? isEnabled,
    Map<String, dynamic>? config,
    int? activeHourStart,
    int? activeHourEnd,
    bool clearActiveWindow = false,
    int? cooldownSeconds,
    TriggerQueuePolicy? queuePolicy,
  }) {
    return RoutineTrigger(
      id: id ?? this.id,
      type: type ?? this.type,
      isEnabled: isEnabled ?? this.isEnabled,
      config: config ?? Map<String, dynamic>.from(this.config),
      activeHourStart: clearActiveWindow
          ? null
          : (activeHourStart ?? this.activeHourStart),
      activeHourEnd:
          clearActiveWindow ? null : (activeHourEnd ?? this.activeHourEnd),
      cooldownSeconds: cooldownSeconds ?? this.cooldownSeconds,
      queuePolicy: queuePolicy ?? this.queuePolicy,
    );
  }
}

/// Incoming trigger event emitted by Android native listeners or simulated in UI.
class TriggerEvent {
  final String eventId;
  final String triggerType;
  final Map<String, dynamic> payload;
  final DateTime receivedAt;

  TriggerEvent({
    String? eventId,
    required this.triggerType,
    Map<String, dynamic>? payload,
    DateTime? receivedAt,
  })  : eventId = eventId ??
            'evt_${triggerType}_${DateTime.now().microsecondsSinceEpoch}',
        payload = Map<String, dynamic>.unmodifiable(payload ?? const {}),
        receivedAt = receivedAt ?? DateTime.now();

  factory TriggerEvent.fromMap(Map<dynamic, dynamic> raw) {
    final rawPayload = raw['payload'];
    final payloadMap = rawPayload is Map
        ? rawPayload.map(
            (key, value) => MapEntry(key.toString(), value),
          )
        : <String, dynamic>{};

    final rawTime = JsonHelpers.asOptionalText(raw['received_at']) ??
        JsonHelpers.asOptionalText(raw['timestamp']);
    return TriggerEvent(
      eventId: JsonHelpers.asOptionalText(raw['event_id']),
      triggerType: JsonHelpers.asOptionalText(raw['trigger_type']) ?? '',
      payload: payloadMap,
      receivedAt:
          rawTime != null ? (DateTime.tryParse(rawTime) ?? DateTime.now()) : null,
    );
  }

  Map<String, dynamic> toMap() => {
        'event_id': eventId,
        'trigger_type': triggerType,
        'payload': Map<String, dynamic>.from(payload),
        'received_at': receivedAt.toIso8601String(),
      };
}

/// Outcome returned by [TriggerRegistry.simulateEvaluation] for dry-run inspection.
class TriggerSimulationResult {
  final bool matched;
  final String reason;
  final RoutineTrigger? matchedTrigger;
  final List<String> triggerEvaluations;
  final String renderedGoalPrompt;
  final String renderedSuccessCriteria;
  final String triggerContextBlock;

  const TriggerSimulationResult({
    required this.matched,
    required this.reason,
    this.matchedTrigger,
    this.triggerEvaluations = const [],
    this.renderedGoalPrompt = '',
    this.renderedSuccessCriteria = '',
    this.triggerContextBlock = '',
  });
}
