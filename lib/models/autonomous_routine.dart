import 'dart:convert';
import '../utils/json_helpers.dart';
import 'routine_trigger.dart';

enum RoutineExecutionMode {
  autonomous,
  supervised,
}

enum RoutineTelegramNotifyLevel {
  off,
  hitlOnly,
  basic,
  important,
  detailed;

  bool get allowsHitl => this != RoutineTelegramNotifyLevel.off;

  bool get sendsStatusSummary =>
      this == RoutineTelegramNotifyLevel.basic ||
      this == RoutineTelegramNotifyLevel.important ||
      this == RoutineTelegramNotifyLevel.detailed;

  String get label {
    switch (this) {
      case RoutineTelegramNotifyLevel.off:
        return 'Off';
      case RoutineTelegramNotifyLevel.hitlOnly:
        return 'HITL Only';
      case RoutineTelegramNotifyLevel.basic:
        return 'Basic';
      case RoutineTelegramNotifyLevel.important:
        return 'Important Actions';
      case RoutineTelegramNotifyLevel.detailed:
        return 'Detailed Steps';
    }
  }

  String get shortLabel {
    switch (this) {
      case RoutineTelegramNotifyLevel.off:
        return 'Off';
      case RoutineTelegramNotifyLevel.hitlOnly:
        return 'HITL Only';
      case RoutineTelegramNotifyLevel.basic:
        return 'Basic';
      case RoutineTelegramNotifyLevel.important:
        return 'Important';
      case RoutineTelegramNotifyLevel.detailed:
        return 'Detailed';
    }
  }

  String get description {
    switch (this) {
      case RoutineTelegramNotifyLevel.off:
        return 'No Telegram execution updates or HITL prompts for this routine';
      case RoutineTelegramNotifyLevel.hitlOnly:
        return 'Silent on status updates; only sends agent ask_human, notify_user & confirmations';
      case RoutineTelegramNotifyLevel.basic:
        return 'Start, completed, failed, stopped, paused, and postponed summary';
      case RoutineTelegramNotifyLevel.important:
        return 'Basic updates plus skill match, key actions, recovery, and failures';
      case RoutineTelegramNotifyLevel.detailed:
        return 'Every AI step, decision reasoning, latency, evaluator check, and action';
    }
  }

  static RoutineTelegramNotifyLevel fromName(dynamic raw) {
    final normalized = raw
            ?.toString()
            .trim()
            .toLowerCase()
            .replaceAll('_', '')
            .replaceAll('-', '')
            .replaceAll(' ', '') ??
        '';
    for (final value in RoutineTelegramNotifyLevel.values) {
      if (value.name.toLowerCase() == normalized) return value;
    }
    return RoutineTelegramNotifyLevel.basic;
  }
}

enum ScheduleType {
  interval,
  dailyTime,
}

/// Legacy time-only schedule structure kept for backward compatibility with
/// older saved JSON, `TransferBundle`, and existing tests.
class RoutineSchedule {
  final ScheduleType type;
  final int intervalMinutes; // e.g. 15, 30, 60
  final int? dailyHour; // 0-23
  final int? dailyMinute; // 0-59
  final int? activeHourStart; // e.g. 9 (9 AM)
  final int? activeHourEnd; // e.g. 21 (9 PM)
  final bool isEnabled;

  const RoutineSchedule({
    this.type = ScheduleType.interval,
    this.intervalMinutes = 30,
    this.dailyHour,
    this.dailyMinute,
    this.activeHourStart,
    this.activeHourEnd,
    this.isEnabled = true,
  });

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'interval_minutes': intervalMinutes,
        'daily_hour': dailyHour,
        'daily_minute': dailyMinute,
        'active_hour_start': activeHourStart,
        'active_hour_end': activeHourEnd,
        'is_enabled': isEnabled,
      };

  factory RoutineSchedule.fromJson(Map<String, dynamic> json) =>
      RoutineSchedule(
        type: json['type'] == 'dailyTime'
            ? ScheduleType.dailyTime
            : ScheduleType.interval,
        intervalMinutes: JsonHelpers.asInt(json['interval_minutes'], fallback: 30),
        dailyHour: json['daily_hour'] != null
            ? JsonHelpers.asInt(json['daily_hour'], fallback: 9)
            : null,
        dailyMinute: json['daily_minute'] != null
            ? JsonHelpers.asInt(json['daily_minute'], fallback: 0)
            : null,
        activeHourStart: json['active_hour_start'] != null
            ? JsonHelpers.asInt(json['active_hour_start'], fallback: 9)
            : null,
        activeHourEnd: json['active_hour_end'] != null
            ? JsonHelpers.asInt(json['active_hour_end'], fallback: 21)
            : null,
        isEnabled: JsonHelpers.asBool(json['is_enabled'], fallback: true),
      );

  RoutineSchedule copyWith({
    ScheduleType? type,
    int? intervalMinutes,
    int? dailyHour,
    int? dailyMinute,
    int? activeHourStart,
    int? activeHourEnd,
    bool? isEnabled,
  }) {
    return RoutineSchedule(
      type: type ?? this.type,
      intervalMinutes: intervalMinutes ?? this.intervalMinutes,
      dailyHour: dailyHour ?? this.dailyHour,
      dailyMinute: dailyMinute ?? this.dailyMinute,
      activeHourStart: activeHourStart ?? this.activeHourStart,
      activeHourEnd: activeHourEnd ?? this.activeHourEnd,
      isEnabled: isEnabled ?? this.isEnabled,
    );
  }

  /// Whether current local time falls inside the configured active hours window.
  bool isWithinActiveWindow([DateTime? now]) =>
      isHourInActiveWindow(activeHourStart, activeHourEnd, now);

  /// Converts this legacy schedule into a canonical [RoutineTrigger].
  RoutineTrigger toRoutineTrigger({String id = 'legacy_schedule'}) {
    final isDaily = type == ScheduleType.dailyTime;
    return RoutineTrigger(
      id: id,
      type: isDaily
          ? BuiltinTriggerTypes.timeDaily
          : BuiltinTriggerTypes.timeInterval,
      isEnabled: isEnabled,
      activeHourStart: activeHourStart,
      activeHourEnd: activeHourEnd,
      cooldownSeconds: 0,
      queuePolicy: TriggerQueuePolicy.allowStack,
      config: isDaily
          ? {
              'daily_hour': dailyHour ?? 9,
              'daily_minute': dailyMinute ?? 0,
            }
          : {
              'interval_minutes': intervalMinutes,
            },
    );
  }

  /// Extracts a [RoutineSchedule] representation from a time-based [RoutineTrigger].
  static RoutineSchedule fromRoutineTrigger(RoutineTrigger trigger) {
    final isDaily = trigger.type == BuiltinTriggerTypes.timeDaily;
    return RoutineSchedule(
      type: isDaily ? ScheduleType.dailyTime : ScheduleType.interval,
      intervalMinutes: JsonHelpers.asInt(
        trigger.config['interval_minutes'],
        fallback: 30,
      ),
      dailyHour: isDaily
          ? JsonHelpers.asInt(trigger.config['daily_hour'], fallback: 9)
          : null,
      dailyMinute: isDaily
          ? JsonHelpers.asInt(trigger.config['daily_minute'], fallback: 0)
          : null,
      activeHourStart: trigger.activeHourStart,
      activeHourEnd: trigger.activeHourEnd,
      isEnabled: trigger.isEnabled,
    );
  }
}

class RoutineGuardrails {
  static const int minStepsPerRun = 1;
  static const int maxStepsPerRunLimit = 100;
  static const int minDurationMinutes = 1;
  static const int maxDurationMinutesLimit = 60;
  static const int minDurationSeconds = minDurationMinutes * 60;
  static const int maxDurationSecondsLimit = maxDurationMinutesLimit * 60;

  final int maxStepsPerRun;
  final int maxDurationSeconds;
  final int pauseOnConsecutiveFailures;

  const RoutineGuardrails({
    this.maxStepsPerRun = 10,
    this.maxDurationSeconds = 180,
    this.pauseOnConsecutiveFailures = 3,
  });

  Map<String, dynamic> toJson() => {
        'max_steps_per_run': maxStepsPerRun,
        'max_duration_seconds': maxDurationSeconds,
        'pause_on_consecutive_failures': pauseOnConsecutiveFailures,
      };

  factory RoutineGuardrails.fromJson(Map<String, dynamic> json) =>
      RoutineGuardrails(
        maxStepsPerRun: JsonHelpers.asInt(json['max_steps_per_run'], fallback: 10)
            .clamp(minStepsPerRun, maxStepsPerRunLimit),
        maxDurationSeconds: JsonHelpers.asInt(
          json['max_duration_seconds'],
          fallback: 180,
        ).clamp(minDurationSeconds, maxDurationSecondsLimit),
        pauseOnConsecutiveFailures: JsonHelpers.asInt(
          json['pause_on_consecutive_failures'],
          fallback: 3,
        ),
      );

  RoutineGuardrails copyWith({
    int? maxStepsPerRun,
    int? maxDurationSeconds,
    int? pauseOnConsecutiveFailures,
  }) {
    return RoutineGuardrails(
      maxStepsPerRun: maxStepsPerRun ?? this.maxStepsPerRun,
      maxDurationSeconds: maxDurationSeconds ?? this.maxDurationSeconds,
      pauseOnConsecutiveFailures:
          pauseOnConsecutiveFailures ?? this.pauseOnConsecutiveFailures,
    );
  }
}

class AutonomousRoutine {
  final String id;
  final String name;
  final String description;
  final String personaId;
  final String? unlockSkillId;
  final String goalPrompt;
  final String successCriteria;
  final RoutineExecutionMode executionMode;
  final List<RoutineTrigger> triggers;
  final RoutineActiveUserPolicy activeUserPolicy;
  final RoutineSchedule? _legacySchedule;
  final RoutineGuardrails guardrails;
  final RoutineTelegramNotifyLevel telegramNotifyLevel;
  final bool isEnabled;
  final DateTime? lastRunTime;
  final String? lastRunStatus; // 'success', 'failed', 'postponed', 'skipped', 'cancelled'
  final int consecutiveFailures;
  final String? lastFailureReason;

  const AutonomousRoutine({
    required this.id,
    required this.name,
    required this.description,
    required this.personaId,
    this.unlockSkillId,
    required this.goalPrompt,
    required this.successCriteria,
    this.executionMode = RoutineExecutionMode.autonomous,
    this.triggers = const [],
    this.activeUserPolicy = RoutineActiveUserPolicy.postpone5m,
    RoutineSchedule? schedule,
    this.guardrails = const RoutineGuardrails(),
    this.telegramNotifyLevel = RoutineTelegramNotifyLevel.basic,
    this.isEnabled = true,
    this.lastRunTime,
    this.lastRunStatus,
    this.consecutiveFailures = 0,
    this.lastFailureReason,
  }) : _legacySchedule = schedule;

  /// Effective triggers attached to this routine, transparently migrating any
  /// legacy `schedule` passed to the `const` constructor when `triggers` is empty.
  List<RoutineTrigger> get effectiveTriggers {
    if (triggers.isNotEmpty) return triggers;
    if (_legacySchedule != null) {
      return [_legacySchedule.toRoutineTrigger()];
    }
    return const [];
  }

  /// Backward-compatible view of the primary time schedule (first enabled time
  /// trigger, first time trigger, legacy schedule, or a disabled default).
  RoutineSchedule get schedule {
    final list = effectiveTriggers;
    RoutineTrigger? timeTrigger;
    for (final t in list) {
      if (BuiltinTriggerTypes.isTimeTrigger(t.type) && t.isEnabled) {
        timeTrigger = t;
        break;
      }
    }
    timeTrigger ??= list.cast<RoutineTrigger?>().firstWhere(
          (t) => t != null && BuiltinTriggerTypes.isTimeTrigger(t.type),
          orElse: () => null,
        );
    if (timeTrigger != null) {
      return RoutineSchedule.fromRoutineTrigger(timeTrigger);
    }
    return _legacySchedule ?? const RoutineSchedule(isEnabled: false);
  }

  /// All enabled triggers on this routine (ignoring routine-level [isEnabled]).
  List<RoutineTrigger> get enabledTriggers =>
      effectiveTriggers.where((t) => t.isEnabled).toList();

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'persona_id': personaId,
        'unlock_skill_id': unlockSkillId,
        'goal_prompt': goalPrompt,
        'success_criteria': successCriteria,
        'execution_mode': executionMode.name,
        'triggers': effectiveTriggers.map((t) => t.toJson()).toList(),
        'active_user_policy': activeUserPolicy.name,
        'guardrails': guardrails.toJson(),
        'telegram_notify_level': telegramNotifyLevel.name,
        'is_enabled': isEnabled,
        'last_run_time': lastRunTime?.toIso8601String(),
        'last_run_status': lastRunStatus,
        'consecutive_failures': consecutiveFailures,
        'last_failure_reason': lastFailureReason,
      };

  factory AutonomousRoutine.fromJson(Map<String, dynamic> json) {
    final List<RoutineTrigger> parsedTriggers = [];
    final rawTriggers = json['triggers'];
    if (rawTriggers is List) {
      for (final item in rawTriggers) {
        if (item is Map<String, dynamic>) {
          parsedTriggers.add(RoutineTrigger.fromJson(item));
        } else if (item is Map) {
          parsedTriggers.add(
            RoutineTrigger.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    } else if (json['schedule'] is Map) {
      final legacy = RoutineSchedule.fromJson(
        Map<String, dynamic>.from(json['schedule'] as Map),
      );
      parsedTriggers.add(legacy.toRoutineTrigger());
    }

    return AutonomousRoutine(
      id: JsonHelpers.asOptionalText(json['id']) ??
          'routine_${DateTime.now().millisecondsSinceEpoch}',
      name: JsonHelpers.asOptionalText(json['name']) ?? 'Autonomous Routine',
      description: JsonHelpers.asString(json['description']) ?? '',
      personaId:
          JsonHelpers.asOptionalText(json['persona_id']) ?? 'general_assistant',
      unlockSkillId: JsonHelpers.asOptionalText(json['unlock_skill_id']),
      goalPrompt: JsonHelpers.asString(json['goal_prompt']) ?? '',
      successCriteria: JsonHelpers.asString(json['success_criteria']) ?? '',
      executionMode: json['execution_mode'] == 'supervised'
          ? RoutineExecutionMode.supervised
          : RoutineExecutionMode.autonomous,
      triggers: parsedTriggers,
      activeUserPolicy:
          RoutineActiveUserPolicy.fromName(json['active_user_policy']),
      guardrails: json['guardrails'] is Map
          ? RoutineGuardrails.fromJson(
              Map<String, dynamic>.from(json['guardrails'] as Map),
            )
          : const RoutineGuardrails(),
      telegramNotifyLevel: RoutineTelegramNotifyLevel.fromName(
        json['telegram_notify_level'],
      ),
      isEnabled: JsonHelpers.asBool(json['is_enabled'], fallback: true),
      lastRunTime: json['last_run_time'] != null
          ? DateTime.tryParse(json['last_run_time'].toString())
          : null,
      lastRunStatus: JsonHelpers.asOptionalText(json['last_run_status']),
      consecutiveFailures:
          JsonHelpers.asInt(json['consecutive_failures'], fallback: 0),
      lastFailureReason:
          JsonHelpers.asOptionalText(json['last_failure_reason']),
    );
  }

  AutonomousRoutine copyWith({
    String? id,
    String? name,
    String? description,
    String? personaId,
    String? unlockSkillId,
    bool clearUnlockSkillId = false,
    String? goalPrompt,
    String? successCriteria,
    RoutineExecutionMode? executionMode,
    List<RoutineTrigger>? triggers,
    RoutineActiveUserPolicy? activeUserPolicy,
    RoutineSchedule? schedule,
    RoutineGuardrails? guardrails,
    RoutineTelegramNotifyLevel? telegramNotifyLevel,
    bool? isEnabled,
    DateTime? lastRunTime,
    String? lastRunStatus,
    int? consecutiveFailures,
    String? lastFailureReason,
    bool clearLastFailureReason = false,
  }) {
    final resolvedTriggers = triggers ??
        (schedule != null
            ? [
                schedule.toRoutineTrigger(),
                ...effectiveTriggers
                    .where((t) => !BuiltinTriggerTypes.isTimeTrigger(t.type)),
              ]
            : effectiveTriggers);

    return AutonomousRoutine(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      personaId: personaId ?? this.personaId,
      unlockSkillId:
          clearUnlockSkillId ? null : (unlockSkillId ?? this.unlockSkillId),
      goalPrompt: goalPrompt ?? this.goalPrompt,
      successCriteria: successCriteria ?? this.successCriteria,
      executionMode: executionMode ?? this.executionMode,
      triggers: resolvedTriggers,
      activeUserPolicy: activeUserPolicy ?? this.activeUserPolicy,
      guardrails: guardrails ?? this.guardrails,
      telegramNotifyLevel: telegramNotifyLevel ?? this.telegramNotifyLevel,
      isEnabled: isEnabled ?? this.isEnabled,
      lastRunTime: lastRunTime ?? this.lastRunTime,
      lastRunStatus: lastRunStatus ?? this.lastRunStatus,
      consecutiveFailures: consecutiveFailures ?? this.consecutiveFailures,
      lastFailureReason: clearLastFailureReason
          ? null
          : (lastFailureReason ?? this.lastFailureReason),
    );
  }

  String toPrettyJson() {
    const encoder = JsonEncoder.withIndent('  ');
    return encoder.convert(toJson());
  }
}
