import '../models/autonomous_routine.dart';
import '../models/routine_trigger.dart';
import '../utils/json_helpers.dart';

/// Broad category used to organize triggers in the UI and documentation.
enum TriggerCategory {
  schedule,
  notification,
  communication,
  system,
}

/// Declarative input widget types supported by the Trigger Builder UI.
enum TriggerFieldType {
  text,
  intSlider,
  intInput,
  timeOfDay,
  toggle,
  singleSelect,
  appPackageList,
}

/// Android permissions / special access required or optionally used by a trigger.
enum TriggerPermissionType {
  exactAlarm,
  notificationAccess,
  receiveSms,
  readPhoneState,
  readCallLog,
  contacts;

  String get displayName {
    switch (this) {
      case TriggerPermissionType.exactAlarm:
        return 'Alarms & Reminders';
      case TriggerPermissionType.notificationAccess:
        return 'Notification Access';
      case TriggerPermissionType.receiveSms:
        return 'Receive SMS';
      case TriggerPermissionType.readPhoneState:
        return 'Phone State';
      case TriggerPermissionType.readCallLog:
        return 'Call Log (Caller ID)';
      case TriggerPermissionType.contacts:
        return 'Contacts (Name Lookup)';
    }
  }
}

class TriggerSelectOption {
  final String value;
  final String label;

  const TriggerSelectOption({required this.value, required this.label});
}

/// Schema definition for one configurable parameter inside a [TriggerDescriptor].
class TriggerConfigField {
  final String key;
  final String label;
  final TriggerFieldType fieldType;
  final dynamic defaultValue;
  final int? min;
  final int? max;
  final int? divisions;
  final List<TriggerSelectOption> options;
  final String? helperText;
  final String? hintText;

  const TriggerConfigField({
    required this.key,
    required this.label,
    required this.fieldType,
    this.defaultValue,
    this.min,
    this.max,
    this.divisions,
    this.options = const [],
    this.helperText,
    this.hintText,
  });
}

/// Documents one payload field emitted by a trigger for `{{trigger.*}}` templating.
class TriggerPayloadField {
  final String key;
  final String description;
  final String example;

  const TriggerPayloadField({
    required this.key,
    required this.description,
    required this.example,
  });
}

/// Declarative registration entry describing a trigger type's schema,
/// permissions, matching logic, and UI summary formatting.
class TriggerDescriptor {
  final String typeId;
  final String displayName;
  final String description;
  final TriggerCategory category;
  final String iconKey;
  final bool isTimeBased;
  final int defaultCooldownSeconds;
  final TriggerQueuePolicy defaultQueuePolicy;
  final List<TriggerConfigField> configFields;
  final List<TriggerPayloadField> payloadFields;
  final List<TriggerPermissionType> requiredPermissions;
  final List<TriggerPermissionType> optionalPermissions;
  final bool Function(RoutineTrigger trigger, TriggerEvent event) matcher;
  final String Function(RoutineTrigger trigger) summaryFormatter;
  final Map<String, dynamic> Function()? defaultConfigBuilder;

  const TriggerDescriptor({
    required this.typeId,
    required this.displayName,
    required this.description,
    required this.category,
    required this.iconKey,
    this.isTimeBased = false,
    this.defaultCooldownSeconds = 30,
    this.defaultQueuePolicy = TriggerQueuePolicy.skipIfQueuedOrRunning,
    this.configFields = const [],
    this.payloadFields = const [],
    this.requiredPermissions = const [],
    this.optionalPermissions = const [],
    required this.matcher,
    required this.summaryFormatter,
    this.defaultConfigBuilder,
  });

  Map<String, dynamic> buildDefaultConfig() {
    if (defaultConfigBuilder != null) return defaultConfigBuilder!();
    final map = <String, dynamic>{};
    for (final field in configFields) {
      if (field.defaultValue != null) {
        map[field.key] = field.defaultValue is List
            ? List<dynamic>.from(field.defaultValue as List)
            : field.defaultValue;
      }
    }
    return map;
  }
}

/// Central extensible registry for built-in and future routine triggers.
class TriggerRegistry {
  static final TriggerRegistry _instance = TriggerRegistry._internal();
  factory TriggerRegistry() => _instance;

  TriggerRegistry._internal() {
    _registerBuiltins();
  }

  final Map<String, TriggerDescriptor> _descriptors = {};

  static final RegExp _templatePattern = RegExp(r'\{\{\s*trigger\.([a-zA-Z0-9_]+)\s*\}\}');

  /// Registers or overrides a [TriggerDescriptor].
  void register(TriggerDescriptor descriptor) {
    _descriptors[descriptor.typeId] = descriptor;
  }

  /// Removes a custom descriptor (primarily for test isolation).
  void unregister(String typeId) {
    _descriptors.remove(typeId);
  }

  TriggerDescriptor? getDescriptor(String typeId) => _descriptors[typeId];

  List<TriggerDescriptor> getAllDescriptors() =>
      List.unmodifiable(_descriptors.values);

  List<TriggerDescriptor> getEventDescriptors() => List.unmodifiable(
        _descriptors.values.where((d) => !d.isTimeBased),
      );

  /// Creates a new [RoutineTrigger] populated with descriptor defaults.
  RoutineTrigger createDefaultTrigger(
    String typeId, {
    String? id,
    bool isEnabled = true,
  }) {
    final descriptor = _descriptors[typeId];
    return RoutineTrigger(
      id: id ?? 'trig_${typeId}_${DateTime.now().microsecondsSinceEpoch}',
      type: typeId,
      isEnabled: isEnabled,
      config: descriptor?.buildDefaultConfig() ?? const {},
      cooldownSeconds: descriptor?.defaultCooldownSeconds ?? 30,
      queuePolicy:
          descriptor?.defaultQueuePolicy ?? TriggerQueuePolicy.skipIfQueuedOrRunning,
    );
  }

  /// Validates a regex string when `useRegex` is enabled; returns error message or null.
  static String? validateRegex(String? pattern) {
    final trimmed = pattern?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    try {
      RegExp(trimmed, caseSensitive: false);
      return null;
    } catch (e) {
      return 'Invalid regex: $e';
    }
  }

  /// Safe substring or regex match helper. Empty [pattern] matches everything.
  static bool matchesTextFilter(
    String? pattern,
    String haystack, {
    bool useRegex = false,
    bool digitFallback = false,
  }) {
    final cleanPattern = pattern?.trim() ?? '';
    if (cleanPattern.isEmpty) return true;
    final cleanHaystack = haystack.trim();
    if (cleanHaystack.isEmpty) return false;

    if (useRegex) {
      try {
        return RegExp(cleanPattern, caseSensitive: false, dotAll: true)
            .hasMatch(cleanHaystack);
      } catch (_) {
        return false;
      }
    }

    if (cleanHaystack.toLowerCase().contains(cleanPattern.toLowerCase())) {
      return true;
    }

    if (digitFallback) {
      final patternDigits = cleanPattern.replaceAll(RegExp(r'[^0-9]'), '');
      final haystackDigits = cleanHaystack.replaceAll(RegExp(r'[^0-9]'), '');
      if (patternDigits.length >= 4 && haystackDigits.contains(patternDigits)) {
        return true;
      }
    }
    return false;
  }

  /// Evaluates whether [trigger] matches [event].
  bool matches(RoutineTrigger trigger, TriggerEvent event) {
    if (!trigger.isEnabled || trigger.type != event.triggerType) return false;
    final descriptor = _descriptors[trigger.type];
    if (descriptor == null) return false;
    return descriptor.matcher(trigger, event);
  }

  /// Formats a short human-readable summary for a single trigger chip/badge.
  String summarizeTrigger(RoutineTrigger trigger) {
    final descriptor = _descriptors[trigger.type];
    if (descriptor != null) {
      return descriptor.summaryFormatter(trigger);
    }
    return trigger.type;
  }

  /// Formats a compact summary of all enabled triggers on [routine].
  String summarizeRoutineTriggers(AutonomousRoutine routine) {
    final active = routine.enabledTriggers;
    if (active.isEmpty) return 'Manual only';
    return active.map(summarizeTrigger).join(' • ');
  }

  /// Collects unique required permissions for all enabled triggers on [routine].
  Set<TriggerPermissionType> requiredPermissionsForRoutine(
    AutonomousRoutine routine,
  ) {
    final perms = <TriggerPermissionType>{};
    for (final t in routine.enabledTriggers) {
      final desc = _descriptors[t.type];
      if (desc != null) {
        perms.addAll(desc.requiredPermissions);
      }
    }
    return perms;
  }

  /// Collects unique optional permissions for all enabled triggers on [routine].
  Set<TriggerPermissionType> optionalPermissionsForRoutine(
    AutonomousRoutine routine,
  ) {
    final perms = <TriggerPermissionType>{};
    for (final t in routine.enabledTriggers) {
      final desc = _descriptors[t.type];
      if (desc != null) {
        perms.addAll(desc.optionalPermissions);
      }
    }
    return perms;
  }

  /// Substitutes `{{trigger.<key>}}` placeholders in [template].
  String renderTemplate(String template, TriggerEvent event) {
    if (template.isEmpty || !template.contains('{{')) return template;
    return template.replaceAllMapped(_templatePattern, (match) {
      final key = (match.group(1) ?? '').trim();
      return _resolveTriggerField(event, key);
    });
  }

  String _resolveTriggerField(TriggerEvent event, String key) {
    if (key == 'type' || key == 'trigger_type') return event.triggerType;
    if (key == 'received_at' || key == 'event_time') {
      return event.receivedAt.toIso8601String();
    }
    final direct = event.payload[key];
    if (direct != null && direct.toString().trim().isNotEmpty) {
      return direct.toString();
    }
    // Helpful fallbacks across notification/SMS/call schemas
    if (key == 'text') {
      return JsonHelpers.asOptionalText(event.payload['big_text']) ??
          JsonHelpers.asOptionalText(event.payload['body']) ??
          '';
    }
    if (key == 'body') {
      return JsonHelpers.asOptionalText(event.payload['text']) ??
          JsonHelpers.asOptionalText(event.payload['big_text']) ??
          '';
    }
    if (key == 'sender') {
      return JsonHelpers.asOptionalText(event.payload['contact_name']) ??
          JsonHelpers.asOptionalText(event.payload['phone_number']) ??
          JsonHelpers.asOptionalText(event.payload['title']) ??
          '';
    }
    if (key == 'phone_number') {
      return JsonHelpers.asOptionalText(event.payload['sender']) ?? '';
    }
    return '';
  }

  /// Formats a bounded prompt block describing the triggering event for [TaskExecutor].
  String buildPromptContextBlock(TriggerEvent event) {
    final buffer = StringBuffer();
    final desc = _descriptors[event.triggerType];
    buffer.writeln(
      'TRIGGER EVENT (${desc?.displayName ?? event.triggerType}):',
    );
    buffer.writeln('- trigger_type: ${event.triggerType}');
    buffer.writeln('- received_at: ${event.receivedAt.toIso8601String()}');

    const orderedKeys = [
      'app_name',
      'package',
      'channel_id',
      'call_event',
      'contact_name',
      'sender',
      'phone_number',
      'title',
      'sub_text',
      'text',
      'big_text',
      'body',
      'boot_action',
      'delay_seconds',
      'timestamp',
    ];

    final seen = <String>{};
    void appendField(String key, dynamic val) {
      if (val == null) return;
      final str = val.toString().trim();
      if (str.isEmpty) return;
      final capped = str.length > 1200 ? '${str.substring(0, 1200)}...' : str;
      buffer.writeln('- $key: $capped');
    }

    for (final key in orderedKeys) {
      if (event.payload.containsKey(key)) {
        seen.add(key);
        appendField(key, event.payload[key]);
      }
    }
    for (final entry in event.payload.entries) {
      if (seen.contains(entry.key) ||
          entry.key == 'is_ongoing' ||
          entry.key == 'is_group_summary' ||
          entry.key == 'notification_key') {
        continue;
      }
      appendField(entry.key, entry.value);
    }
    return buffer.toString().trim();
  }

  /// Simulates how [routine] evaluates [event] for Dry-Run UI testing and unit tests.
  TriggerSimulationResult simulateEvaluation(
    AutonomousRoutine routine,
    TriggerEvent event, {
    DateTime? now,
    bool isUserActive = false,
    Map<String, DateTime> lastFiredAt = const {},
  }) {
    final evalTime = now ?? DateTime.now();
    final evaluations = <String>[];
    final triggers = routine.effectiveTriggers;

    if (!routine.isEnabled) {
      evaluations.add('Warning: Routine is currently disabled (evaluating triggers anyway for dry-run).');
    }
    if (triggers.isEmpty) {
      return TriggerSimulationResult(
        matched: false,
        reason: 'Routine has no triggers configured.',
        triggerEvaluations: evaluations,
        renderedGoalPrompt: renderTemplate(routine.goalPrompt, event),
        renderedSuccessCriteria: renderTemplate(routine.successCriteria, event),
        triggerContextBlock: buildPromptContextBlock(event),
      );
    }

    RoutineTrigger? winningTrigger;
    String? skipReason;

    for (final t in triggers) {
      final summary = summarizeTrigger(t);
      if (!t.isEnabled) {
        evaluations.add('[$summary] Disabled — skipped');
        continue;
      }
      if (t.type != event.triggerType) {
        evaluations.add('[$summary] Type mismatch (${t.type} != ${event.triggerType})');
        continue;
      }
      if (!matches(t, event)) {
        evaluations.add('[$summary] Filter criteria did not match event payload');
        continue;
      }
      if (!t.isWithinActiveWindow(evalTime)) {
        evaluations.add(
          '[$summary] Matched payload, but outside active hours (${t.activeHourStart}:00–${t.activeHourEnd}:00)',
        );
        skipReason ??= 'Outside configured active hours window.';
        continue;
      }
      final cooldownKey = '${routine.id}::${t.id}';
      final prev = lastFiredAt[cooldownKey];
      if (prev != null && t.cooldownSeconds > 0) {
        final elapsed = evalTime.difference(prev).inSeconds;
        if (elapsed < t.cooldownSeconds) {
          final remaining = t.cooldownSeconds - elapsed;
          evaluations.add('[$summary] Cooldown active (${remaining}s remaining)');
          skipReason ??= 'Trigger cooldown active (${remaining}s remaining).';
          continue;
        }
      }

      evaluations.add('[$summary] MATCHED');
      winningTrigger ??= t;
    }

    final renderedGoal = renderTemplate(routine.goalPrompt, event);
    final renderedCriteria = renderTemplate(routine.successCriteria, event);
    final contextBlock = buildPromptContextBlock(event);

    if (winningTrigger == null) {
      return TriggerSimulationResult(
        matched: false,
        reason: skipReason ?? 'No enabled trigger matched this event.',
        triggerEvaluations: evaluations,
        renderedGoalPrompt: renderedGoal,
        renderedSuccessCriteria: renderedCriteria,
        triggerContextBlock: contextBlock,
      );
    }

    var finalReason = 'Matched trigger "${summarizeTrigger(winningTrigger)}".';
    if (isUserActive) {
      switch (routine.activeUserPolicy) {
        case RoutineActiveUserPolicy.postpone5m:
          finalReason += ' User active: would postpone 5 minutes preserving payload.';
          break;
        case RoutineActiveUserPolicy.skip:
          finalReason += ' User active: would skip execution.';
          break;
        case RoutineActiveUserPolicy.runImmediately:
          finalReason += ' User active: would run immediately.';
          break;
      }
    } else {
      finalReason += ' Ready to enqueue (${winningTrigger.queuePolicy.label}).';
    }

    return TriggerSimulationResult(
      matched: true,
      reason: finalReason,
      matchedTrigger: winningTrigger,
      triggerEvaluations: evaluations,
      renderedGoalPrompt: renderedGoal,
      renderedSuccessCriteria: renderedCriteria,
      triggerContextBlock: contextBlock,
    );
  }

  /// Extracts a useful sender/app summary from a trigger payload for notifications or ledger.
  static Map<String, String> extractAuditFields(
    String? triggerType,
    Map<String, dynamic>? payload,
  ) {
    final map = payload ?? const <String, dynamic>{};
    final pkg = JsonHelpers.asOptionalText(map['package']) ??
        (triggerType == BuiltinTriggerTypes.newSms
            ? 'sms'
            : (triggerType == BuiltinTriggerTypes.incomingCall
                ? 'phone'
                : 'unknown'));
    final sender = JsonHelpers.asOptionalText(map['contact_name']) ??
        JsonHelpers.asOptionalText(map['sender']) ??
        JsonHelpers.asOptionalText(map['phone_number']) ??
        JsonHelpers.asOptionalText(map['title']) ??
        JsonHelpers.asOptionalText(map['app_name']) ??
        '';
    final snippet = JsonHelpers.asOptionalText(map['text']) ??
        JsonHelpers.asOptionalText(map['big_text']) ??
        JsonHelpers.asOptionalText(map['body']) ??
        JsonHelpers.asOptionalText(map['title']) ??
        '';
    return {
      'package': pkg,
      'sender': sender,
      'snippet': snippet,
    };
  }

  void _registerBuiltins() {
    register(TriggerDescriptor(
      typeId: BuiltinTriggerTypes.timeInterval,
      displayName: 'Periodic Interval',
      description: 'Runs automatically on a repeating minute interval.',
      category: TriggerCategory.schedule,
      iconKey: 'timer',
      isTimeBased: true,
      defaultCooldownSeconds: 0,
      defaultQueuePolicy: TriggerQueuePolicy.allowStack,
      requiredPermissions: const [TriggerPermissionType.exactAlarm],
      configFields: const [
        TriggerConfigField(
          key: 'interval_minutes',
          label: 'Run Every (minutes)',
          fieldType: TriggerFieldType.intSlider,
          defaultValue: 30,
          min: 10,
          max: 240,
          divisions: 23,
        ),
      ],
      payloadFields: const [
        TriggerPayloadField(
          key: 'scheduled_at',
          description: 'ISO timestamp when the alarm fired',
          example: '2026-12-01T09:30:00Z',
        ),
      ],
      defaultConfigBuilder: () => {'interval_minutes': 30},
      matcher: (_, event) => event.triggerType == BuiltinTriggerTypes.timeInterval,
      summaryFormatter: (trigger) {
        final mins = JsonHelpers.asInt(
          trigger.config['interval_minutes'],
          fallback: 30,
        );
        return 'Every ${mins}m';
      },
    ));

    register(TriggerDescriptor(
      typeId: BuiltinTriggerTypes.timeDaily,
      displayName: 'Daily Specific Time',
      description: 'Runs once every day at a configured local hour and minute.',
      category: TriggerCategory.schedule,
      iconKey: 'schedule',
      isTimeBased: true,
      defaultCooldownSeconds: 0,
      defaultQueuePolicy: TriggerQueuePolicy.allowStack,
      requiredPermissions: const [TriggerPermissionType.exactAlarm],
      configFields: const [
        TriggerConfigField(
          key: 'daily_time',
          label: 'Daily Trigger Time',
          fieldType: TriggerFieldType.timeOfDay,
          defaultValue: {'daily_hour': 9, 'daily_minute': 0},
        ),
      ],
      payloadFields: const [
        TriggerPayloadField(
          key: 'scheduled_at',
          description: 'ISO timestamp when the daily alarm fired',
          example: '2026-12-01T09:00:00Z',
        ),
      ],
      defaultConfigBuilder: () => {'daily_hour': 9, 'daily_minute': 0},
      matcher: (_, event) => event.triggerType == BuiltinTriggerTypes.timeDaily,
      summaryFormatter: (trigger) {
        final h = JsonHelpers.asInt(trigger.config['daily_hour'], fallback: 9)
            .toString()
            .padLeft(2, '0');
        final m = JsonHelpers.asInt(trigger.config['daily_minute'], fallback: 0)
            .toString()
            .padLeft(2, '0');
        return 'Daily $h:$m';
      },
    ));

    register(TriggerDescriptor(
      typeId: BuiltinTriggerTypes.newNotification,
      displayName: 'New Notification',
      description:
          'Triggers when another app posts a notification matching optional app/title/text filters.',
      category: TriggerCategory.notification,
      iconKey: 'notifications',
      isTimeBased: false,
      defaultCooldownSeconds: 30,
      defaultQueuePolicy: TriggerQueuePolicy.skipIfQueuedOrRunning,
      requiredPermissions: const [TriggerPermissionType.notificationAccess],
      configFields: const [
        TriggerConfigField(
          key: 'package_names',
          label: 'Source Apps (leave empty for any app)',
          fieldType: TriggerFieldType.appPackageList,
          defaultValue: <String>[],
          helperText: 'Pick installed apps or enter package names like com.whatsapp',
        ),
        TriggerConfigField(
          key: 'title_filter',
          label: 'Title Filter (optional)',
          fieldType: TriggerFieldType.text,
          defaultValue: '',
          hintText: 'e.g. Mom or Urgent',
        ),
        TriggerConfigField(
          key: 'text_filter',
          label: 'Body Text Filter (optional)',
          fieldType: TriggerFieldType.text,
          defaultValue: '',
          hintText: 'e.g. meeting or OTP',
        ),
        TriggerConfigField(
          key: 'use_regex',
          label: 'Treat Filters as Regex',
          fieldType: TriggerFieldType.toggle,
          defaultValue: false,
        ),
        TriggerConfigField(
          key: 'ignore_ongoing',
          label: 'Ignore Ongoing / Background Notifications',
          fieldType: TriggerFieldType.toggle,
          defaultValue: true,
          helperText: 'Skips music players, foreground services, and progress bars',
        ),
        TriggerConfigField(
          key: 'ignore_group_summary',
          label: 'Ignore Group Summary Containers',
          fieldType: TriggerFieldType.toggle,
          defaultValue: true,
          helperText: 'Avoids duplicate triggers from bundled summary headers',
        ),
      ],
      payloadFields: const [
        TriggerPayloadField(
          key: 'package',
          description: 'Android package name of the notifying app',
          example: 'com.whatsapp',
        ),
        TriggerPayloadField(
          key: 'app_name',
          description: 'Human-readable app label',
          example: 'WhatsApp',
        ),
        TriggerPayloadField(
          key: 'title',
          description: 'Notification title (often sender or chat name)',
          example: 'Alice',
        ),
        TriggerPayloadField(
          key: 'text',
          description: 'Notification message text',
          example: 'Are we still on for 4pm?',
        ),
        TriggerPayloadField(
          key: 'big_text',
          description: 'Expanded notification body when available',
          example: 'Are we still on for 4pm at the office?',
        ),
      ],
      defaultConfigBuilder: () => {
        'package_names': <String>[],
        'title_filter': '',
        'text_filter': '',
        'use_regex': false,
        'ignore_ongoing': true,
        'ignore_group_summary': true,
      },
      matcher: (trigger, event) {
        final cfg = trigger.config;
        final payload = event.payload;

        final ignoreOngoing =
            JsonHelpers.asBool(cfg['ignore_ongoing'], fallback: true);
        if (ignoreOngoing &&
            JsonHelpers.asBool(payload['is_ongoing'], fallback: false)) {
          return false;
        }

        final ignoreGroupSummary =
            JsonHelpers.asBool(cfg['ignore_group_summary'], fallback: true);
        if (ignoreGroupSummary &&
            JsonHelpers.asBool(payload['is_group_summary'], fallback: false)) {
          return false;
        }

        final allowedPackages = JsonHelpers.asStringList(cfg['package_names'])
            .map((p) => p.toLowerCase())
            .toSet();
        if (allowedPackages.isNotEmpty) {
          final incomingPkg =
              (JsonHelpers.asOptionalText(payload['package']) ?? '')
                  .toLowerCase();
          if (!allowedPackages.contains(incomingPkg)) return false;
        }

        final useRegex = JsonHelpers.asBool(cfg['use_regex'], fallback: false);
        final titleFilter = JsonHelpers.asOptionalText(cfg['title_filter']);
        final incomingTitle = JsonHelpers.asString(payload['title']) ?? '';
        if (!matchesTextFilter(titleFilter, incomingTitle, useRegex: useRegex)) {
          return false;
        }

        final textFilter = JsonHelpers.asOptionalText(cfg['text_filter']);
        final incomingBody = [
          JsonHelpers.asString(payload['text']) ?? '',
          JsonHelpers.asString(payload['big_text']) ?? '',
          JsonHelpers.asString(payload['sub_text']) ?? '',
        ].where((e) => e.trim().isNotEmpty).join(' ');
        if (!matchesTextFilter(textFilter, incomingBody, useRegex: useRegex)) {
          return false;
        }

        return true;
      },
      summaryFormatter: (trigger) {
        final pkgs = JsonHelpers.asStringList(trigger.config['package_names']);
        if (pkgs.isEmpty) return 'Notification (Any App)';
        if (pkgs.length == 1) return 'Notification (${pkgs.first.split('.').last})';
        return 'Notification (${pkgs.length} apps)';
      },
    ));

    register(TriggerDescriptor(
      typeId: BuiltinTriggerTypes.bootCompleted,
      displayName: 'Device Boot Complete',
      description:
          'Runs once after Android finishes booting (with a settle delay for services and network).',
      category: TriggerCategory.system,
      iconKey: 'power',
      isTimeBased: false,
      defaultCooldownSeconds: 60,
      defaultQueuePolicy: TriggerQueuePolicy.skipIfQueuedOrRunning,
      requiredPermissions: const [],
      configFields: const [
        TriggerConfigField(
          key: 'delay_seconds',
          label: 'Startup Settle Delay (seconds)',
          fieldType: TriggerFieldType.intSlider,
          defaultValue: 30,
          min: 0,
          max: 300,
          divisions: 30,
          helperText: 'Waits for AccessibilityService & connectivity after boot',
        ),
      ],
      payloadFields: const [
        TriggerPayloadField(
          key: 'boot_action',
          description: 'Android boot broadcast action received',
          example: 'android.intent.action.BOOT_COMPLETED',
        ),
        TriggerPayloadField(
          key: 'delay_seconds',
          description: 'Configured startup settle delay in seconds',
          example: '30',
        ),
      ],
      defaultConfigBuilder: () => {'delay_seconds': 30},
      matcher: (_, event) => event.triggerType == BuiltinTriggerTypes.bootCompleted,
      summaryFormatter: (trigger) {
        final delay =
            JsonHelpers.asInt(trigger.config['delay_seconds'], fallback: 30);
        return delay > 0 ? 'On Boot (+${delay}s)' : 'On Boot';
      },
    ));

    register(TriggerDescriptor(
      typeId: BuiltinTriggerTypes.incomingCall,
      displayName: 'Incoming Call',
      description:
          'Triggers on a missed or ringing incoming phone call, optionally filtered by caller.',
      category: TriggerCategory.communication,
      iconKey: 'call',
      isTimeBased: false,
      defaultCooldownSeconds: 30,
      defaultQueuePolicy: TriggerQueuePolicy.skipIfQueuedOrRunning,
      requiredPermissions: const [TriggerPermissionType.readPhoneState],
      optionalPermissions: const [
        TriggerPermissionType.readCallLog,
        TriggerPermissionType.contacts,
      ],
      configFields: const [
        TriggerConfigField(
          key: 'call_event',
          label: 'Call Event Phase',
          fieldType: TriggerFieldType.singleSelect,
          defaultValue: 'missed_call',
          options: [
            TriggerSelectOption(
              value: 'missed_call',
              label: 'Missed Call (Recommended)',
            ),
            TriggerSelectOption(
              value: 'ringing',
              label: 'While Ringing (Immediate)',
            ),
          ],
          helperText:
              'Missed Call runs after ringing ends unanswered without interrupting the In-Call screen',
        ),
        TriggerConfigField(
          key: 'caller_filter',
          label: 'Caller Number / Contact Filter (optional)',
          fieldType: TriggerFieldType.text,
          defaultValue: '',
          hintText: 'Leave empty for any caller, or enter name/digits',
        ),
        TriggerConfigField(
          key: 'use_regex',
          label: 'Treat Caller Filter as Regex',
          fieldType: TriggerFieldType.toggle,
          defaultValue: false,
        ),
      ],
      payloadFields: const [
        TriggerPayloadField(
          key: 'call_event',
          description: 'Call event type (missed_call or ringing)',
          example: 'missed_call',
        ),
        TriggerPayloadField(
          key: 'phone_number',
          description: 'Incoming phone number (if Call Log permission granted)',
          example: '+15551234567',
        ),
        TriggerPayloadField(
          key: 'contact_name',
          description: 'Matched contact name (if Contacts permission granted)',
          example: 'Mom',
        ),
      ],
      defaultConfigBuilder: () => {
        'call_event': 'missed_call',
        'caller_filter': '',
        'use_regex': false,
      },
      matcher: (trigger, event) {
        final cfg = trigger.config;
        final payload = event.payload;
        final wantedPhase =
            JsonHelpers.asOptionalText(cfg['call_event']) ?? 'missed_call';
        final actualPhase =
            JsonHelpers.asOptionalText(payload['call_event']) ?? 'missed_call';
        if (wantedPhase != 'any' && wantedPhase != actualPhase) {
          return false;
        }

        final filter = JsonHelpers.asOptionalText(cfg['caller_filter']);
        if (filter == null) return true; // Wildcard works even without READ_CALL_LOG

        final combined = [
          JsonHelpers.asString(payload['phone_number']) ?? '',
          JsonHelpers.asString(payload['contact_name']) ?? '',
        ].where((e) => e.trim().isNotEmpty).join(' ');

        final useRegex = JsonHelpers.asBool(cfg['use_regex'], fallback: false);
        return matchesTextFilter(
          filter,
          combined,
          useRegex: useRegex,
          digitFallback: !useRegex,
        );
      },
      summaryFormatter: (trigger) {
        final phase = JsonHelpers.asOptionalText(trigger.config['call_event']) ??
            'missed_call';
        final filter =
            JsonHelpers.asOptionalText(trigger.config['caller_filter']);
        final base = phase == 'ringing' ? 'Ringing Call' : 'Missed Call';
        return filter != null ? '$base ($filter)' : base;
      },
    ));

    register(TriggerDescriptor(
      typeId: BuiltinTriggerTypes.newSms,
      displayName: 'New SMS',
      description:
          'Triggers when a new SMS arrives matching optional sender and message filters.',
      category: TriggerCategory.communication,
      iconKey: 'sms',
      isTimeBased: false,
      defaultCooldownSeconds: 15,
      defaultQueuePolicy: TriggerQueuePolicy.allowStack,
      requiredPermissions: const [TriggerPermissionType.receiveSms],
      optionalPermissions: const [TriggerPermissionType.contacts],
      configFields: const [
        TriggerConfigField(
          key: 'sender_filter',
          label: 'Sender / Contact Filter (optional)',
          fieldType: TriggerFieldType.text,
          defaultValue: '',
          hintText: 'Leave empty for any sender, or enter digits/name',
        ),
        TriggerConfigField(
          key: 'body_filter',
          label: 'Message Body Filter (optional)',
          fieldType: TriggerFieldType.text,
          defaultValue: '',
          hintText: 'e.g. verification code or invoice',
        ),
        TriggerConfigField(
          key: 'use_regex',
          label: 'Treat Filters as Regex',
          fieldType: TriggerFieldType.toggle,
          defaultValue: false,
        ),
      ],
      payloadFields: const [
        TriggerPayloadField(
          key: 'sender',
          description: 'Originating phone number or sender ID',
          example: '+15559876543',
        ),
        TriggerPayloadField(
          key: 'contact_name',
          description: 'Matched contact name (if Contacts permission granted)',
          example: 'Bank Alerts',
        ),
        TriggerPayloadField(
          key: 'body',
          description: 'Full SMS message body',
          example: 'Your OTP is 492811',
        ),
      ],
      defaultConfigBuilder: () => {
        'sender_filter': '',
        'body_filter': '',
        'use_regex': false,
      },
      matcher: (trigger, event) {
        final cfg = trigger.config;
        final payload = event.payload;
        final useRegex = JsonHelpers.asBool(cfg['use_regex'], fallback: false);

        final senderFilter = JsonHelpers.asOptionalText(cfg['sender_filter']);
        if (senderFilter != null) {
          final senderHaystack = [
            JsonHelpers.asString(payload['sender']) ?? '',
            JsonHelpers.asString(payload['contact_name']) ?? '',
          ].where((e) => e.trim().isNotEmpty).join(' ');
          if (!matchesTextFilter(
            senderFilter,
            senderHaystack,
            useRegex: useRegex,
            digitFallback: !useRegex,
          )) {
            return false;
          }
        }

        final bodyFilter = JsonHelpers.asOptionalText(cfg['body_filter']);
        final body = JsonHelpers.asString(payload['body']) ?? '';
        if (!matchesTextFilter(bodyFilter, body, useRegex: useRegex)) {
          return false;
        }

        return true;
      },
      summaryFormatter: (trigger) {
        final sender =
            JsonHelpers.asOptionalText(trigger.config['sender_filter']);
        final body = JsonHelpers.asOptionalText(trigger.config['body_filter']);
        if (sender != null) return 'SMS ($sender)';
        if (body != null) return 'SMS ("$body")';
        return 'New SMS';
      },
    ));
  }
}
