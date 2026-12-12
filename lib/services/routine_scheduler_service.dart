import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import '../models/autonomous_routine.dart';
import '../models/hitl_request.dart';
import '../models/routine_trigger.dart';
import 'routine_service.dart';
import 'screen_automation_service.dart';
import 'task_executor.dart';
import 'task_queue_service.dart';
import 'telegram_service.dart';
import 'trigger_registry.dart';

class _RoutineRunContext {
  final String runId;
  final String routineId;
  final bool isManual;
  final String? triggerType;
  final Map<String, dynamic>? triggerPayload;
  bool isSuspended = false;
  String? lastOutcomeStatus;
  VoidCallback? onCancel;

  _RoutineRunContext({
    required this.runId,
    required this.routineId,
    required this.isManual,
    this.triggerType,
    this.triggerPayload,
  });
}

class RoutineSchedulerService {
  static final RoutineSchedulerService _instance =
      RoutineSchedulerService._internal();
  factory RoutineSchedulerService() => _instance;
  RoutineSchedulerService._internal();

  static const _channel = MethodChannel('com.privateagent/accessibility');
  static const Object _routineRunZoneKey = #privateAgentRoutineRunId;
  final ScreenAutomationService _screenService = ScreenAutomationService();
  final RoutineService _routineService = RoutineService();

  bool _initialized = false;
  final Map<String, _RoutineRunContext> _activeRuns = {};
  String? _latestRunId;
  int _runSequence = 0;
  bool _deferredWasLockedInitially = false;

  final Map<String, DateTime> _lastTriggeredAt = {};
  final Set<String> _seenEventIds = {};
  final List<String> _seenEventIdOrder = [];
  DateTime Function()? _clockForTest;

  /// Legacy callback to execute routine with TaskExecutor when triggered
  Future<String> Function(AutonomousRoutine routine, {bool wasLockedInitially})?
      onExecuteRoutineCallback;

  /// Extended callback receiving trigger type and payload context
  Future<String> Function(
    AutonomousRoutine routine, {
    bool wasLockedInitially,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
  })? onExecuteRoutineWithTriggerCallback;

  /// Callback to cancel execution
  VoidCallback? onCancelExecutionCallback;

  /// Optional callback returning an explicit structured outcome
  /// (`'success'`, `'failed'`, `'cancelled'`, `'timeout'`, `'max_steps'`, `'hitl_timeout'`)
  /// for the most recently completed routine execution.
  String? Function()? onGetLastRoutineOutcomeCallback;

  /// Callback when a Telegram message is received natively
  void Function(
    String chatId,
    String text, {
    String? messageId,
    String? replyToMessageId,
  })? onTelegramMessageCallback;

  /// Callback when a Telegram inline keyboard callback_query is received natively
  void Function(String callbackId, String chatId, String messageId, String data)?
      onTelegramCallbackCallback;

  bool get isRoutineRunning {
    final activeSource = TaskQueueService().activeTask?.source;
    return _activeRuns.values.any((r) => !r.isSuspended) ||
        activeSource == QueuedTaskSource.routineScheduled ||
        activeSource == QueuedTaskSource.routineManual ||
        activeSource == QueuedTaskSource.externalTrigger;
  }

  String? get activeRunningRoutineId {
    final activeRoutine = TaskQueueService().activeTask?.routineId;
    if (activeRoutine != null) return activeRoutine;
    for (final ctx in _activeRuns.values) {
      if (!ctx.isSuspended) return ctx.routineId;
    }
    return null;
  }

  _RoutineRunContext? get _currentZoneRunContext {
    final runId = Zone.current[_routineRunZoneKey] as String?;
    if (runId != null && _activeRuns.containsKey(runId)) {
      return _activeRuns[runId];
    }
    return _latestRunId != null ? _activeRuns[_latestRunId] : null;
  }

  /// Registers the cancellation hook for the routine currently executing in
  /// this zone, isolating concurrent suspended/active routine runs.
  void registerCurrentRunCancelHandler(VoidCallback onCancel) {
    final runId = Zone.current[_routineRunZoneKey] as String?;
    if (runId != null) {
      _activeRuns[runId]?.onCancel = onCancel;
    }
  }

  /// Records the structured execution outcome for the routine currently
  /// executing in this zone.
  void setCurrentRunOutcome(String? outcome) {
    final runId = Zone.current[_routineRunZoneKey] as String?;
    if (runId != null) {
      _activeRuns[runId]?.lastOutcomeStatus = outcome;
    }
  }

  @visibleForTesting
  void resetTriggerStateForTest({DateTime Function()? clock}) {
    _lastTriggeredAt.clear();
    _seenEventIds.clear();
    _seenEventIdOrder.clear();
    _activeRuns.clear();
    _latestRunId = null;
    _deferredWasLockedInitially = false;
    _clockForTest = clock;
    onGetLastRoutineOutcomeCallback = null;
  }

  @visibleForTesting
  Map<String, DateTime> get lastTriggeredAtSnapshot =>
      Map.unmodifiable(_lastTriggeredAt);

  DateTime _now() => _clockForTest?.call() ?? DateTime.now();

  Future<void> init({
    Future<String> Function(AutonomousRoutine routine, {bool wasLockedInitially})?
        onExecuteRoutine,
    Future<String> Function(
      AutonomousRoutine routine, {
      bool wasLockedInitially,
      String? triggerType,
      Map<String, dynamic>? triggerPayload,
    })? onExecuteRoutineWithTrigger,
    VoidCallback? onCancelExecution,
    String? Function()? onGetLastRoutineOutcome,
  }) async {
    if (onExecuteRoutineWithTrigger != null) {
      onExecuteRoutineWithTriggerCallback = onExecuteRoutineWithTrigger;
    } else if (onExecuteRoutine != null) {
      onExecuteRoutineCallback = onExecuteRoutine;
      onExecuteRoutineWithTriggerCallback = null;
    }
    if (onCancelExecution != null) onCancelExecutionCallback = onCancelExecution;
    if (onGetLastRoutineOutcome != null) {
      onGetLastRoutineOutcomeCallback = onGetLastRoutineOutcome;
    }

    if (_initialized) return;

    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onRoutineTriggered':
          final args = call.arguments;
          final routineId =
              args is Map ? (args['routine_id'] as String? ?? '') : '';
          final triggerType =
              args is Map ? args['trigger_type'] as String? : null;
          final payload = _decodePayload(
            args is Map
                ? (args['trigger_payload'] ?? args['trigger_payload_json'])
                : null,
          );
          if (routineId.isNotEmpty) {
            unawaited(triggerRoutine(
              routineId,
              triggerType: triggerType,
              triggerPayload: payload,
              source: triggerType != null &&
                      !BuiltinTriggerTypes.isTimeTrigger(triggerType) &&
                      triggerType != 'timer'
                  ? QueuedTaskSource.externalTrigger
                  : QueuedTaskSource.routineScheduled,
            ));
          }
          return true;
        case 'onTriggerEvent':
          final args = call.arguments;
          if (args is Map) {
            final event = TriggerEvent.fromMap(args);
            if (event.triggerType.isNotEmpty) {
              unawaited(handleTriggerEvent(event));
            }
          }
          return true;
        case 'onRoutineStopped':
          final args = call.arguments;
          final clearQueue = args is Map ? (args['clearQueue'] == true) : false;
          cancelActiveRoutine(clearQueue: clearQueue);
          return true;
        case 'onBackgroundServiceStopped':
          debugPrint('Background service stopped by user notification action');
          return true;
        case 'onTelegramMessageReceived':
          final chatId = call.arguments['chatId'] as String? ?? '';
          final text = call.arguments['text'] as String? ?? '';
          final msgId = call.arguments['messageId'] as String?;
          final replyToMsgId = call.arguments['replyToMessageId'] as String?;
          if (chatId.isNotEmpty && text.isNotEmpty) {
            onTelegramMessageCallback?.call(
              chatId,
              text,
              messageId: msgId,
              replyToMessageId: replyToMsgId,
            );
          }
          return true;
        case 'onTelegramCallbackReceived':
          final callbackId = call.arguments['callbackId'] as String? ?? '';
          final chatId = call.arguments['chatId'] as String? ?? '';
          final msgId = call.arguments['messageId'] as String? ?? '';
          final data = call.arguments['data'] as String? ?? '';
          if (callbackId.isNotEmpty && chatId.isNotEmpty && data.isNotEmpty) {
            onTelegramCallbackCallback?.call(callbackId, chatId, msgId, data);
          }
          return true;
      }
      return null;
    });

    _initialized = true;

    await syncAllSchedules();
  }

  static Map<String, dynamic>? _decodePayload(dynamic raw) {
    if (raw == null) return null;
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {}
    }
    return null;
  }

  /// Drain any pending routine or event triggers queued before Dart handler became ready
  Future<void> drainPendingRoutines() async {
    await drainPendingStop();
    await _routineService.init();
    final pendingWithPayload = await _screenService.getPendingRoutineTriggers();
    if (pendingWithPayload.isNotEmpty) {
      final indexed = pendingWithPayload.asMap().entries.toList();
      indexed.sort((a, b) {
        final aRank = _routineService.getPriorityRank(
              a.value['routine_id']?.toString() ?? '',
            ) ??
            (1 << 30);
        final bRank = _routineService.getPriorityRank(
              b.value['routine_id']?.toString() ?? '',
            ) ??
            (1 << 30);
        final cmp = aRank.compareTo(bRank);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
      for (final entry in indexed) {
        final item = entry.value;
        final routineId = item['routine_id']?.toString() ?? '';
        if (routineId.isEmpty) continue;
        final triggerType = item['trigger_type']?.toString();
        final payload = _decodePayload(
          item['trigger_payload'] ?? item['trigger_payload_json'],
        );
        unawaited(triggerRoutine(
          routineId,
          triggerType: triggerType,
          triggerPayload: payload,
          source: triggerType != null &&
                  !BuiltinTriggerTypes.isTimeTrigger(triggerType) &&
                  triggerType != 'timer'
              ? QueuedTaskSource.externalTrigger
              : QueuedTaskSource.routineScheduled,
        ));
      }
    } else {
      final pendingRoutines = await _screenService.getPendingRoutines();
      final indexed = pendingRoutines.asMap().entries.toList();
      indexed.sort((a, b) {
        final aRank = _routineService.getPriorityRank(a.value) ?? (1 << 30);
        final bRank = _routineService.getPriorityRank(b.value) ?? (1 << 30);
        final cmp = aRank.compareTo(bRank);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
      for (final entry in indexed) {
        final routineId = entry.value;
        if (routineId.isNotEmpty) {
          unawaited(triggerRoutine(routineId));
        }
      }
    }
    await drainPendingTriggerEvents();
  }

  /// Drain pending event triggers queued natively before Dart initialized
  Future<void> drainPendingTriggerEvents() async {
    final pendingEvents = await _screenService.getPendingTriggerEvents();
    for (final raw in pendingEvents) {
      final event = TriggerEvent.fromMap(raw);
      if (event.triggerType.isNotEmpty) {
        await handleTriggerEvent(event);
      }
    }
  }

  /// Consume any emergency stop tapped while the MethodChannel was unavailable
  Future<void> drainPendingStop() async {
    final pending = await _screenService.consumePendingStop();
    if (pending.requested) {
      cancelActiveRoutine(clearQueue: pending.clearQueue);
    }
  }

  /// Builds the lightweight trigger subscription index consumed by Android native
  /// receivers and [AgentNotificationListenerService] to avoid unnecessary engine wakeups.
  static Map<String, dynamic> buildNativeTriggerIndex(
    List<AutonomousRoutine> routines,
  ) {
    final enabledEventTypes = <String>{};
    final notificationPackages = <String>{};
    bool notificationWildcard = false;
    bool notificationIncludeOngoing = false;
    bool notificationIncludeGroupSummary = false;
    final bootTriggers = <Map<String, dynamic>>[];
    final policies = <String, String>{};
    bool hasTimeSchedules = false;

    for (final routine in routines) {
      policies[routine.id] = routine.activeUserPolicy.name;
      if (!routine.isEnabled) continue;

      for (final trigger in routine.enabledTriggers) {
        if (BuiltinTriggerTypes.isTimeTrigger(trigger.type)) {
          hasTimeSchedules = true;
          continue;
        }
        enabledEventTypes.add(trigger.type);

        if (trigger.type == BuiltinTriggerTypes.newNotification) {
          final pkgs = (trigger.config['package_names'] is List)
              ? (trigger.config['package_names'] as List)
                  .map((e) => e.toString().trim())
                  .where((e) => e.isNotEmpty)
                  .toList()
              : const <String>[];
          if (pkgs.isEmpty) {
            notificationWildcard = true;
          } else {
            notificationPackages.addAll(pkgs);
          }
          if (trigger.config['ignore_ongoing'] == false) {
            notificationIncludeOngoing = true;
          }
          if (trigger.config['ignore_group_summary'] == false) {
            notificationIncludeGroupSummary = true;
          }
        } else if (trigger.type == BuiltinTriggerTypes.bootCompleted) {
          final rawDelay = trigger.config['delay_seconds'];
          final delay = rawDelay is num
              ? rawDelay.toInt()
              : (int.tryParse(rawDelay?.toString() ?? '') ?? 30);
          bootTriggers.add({
            'routine_id': routine.id,
            'trigger_id': trigger.id,
            'delay_seconds': delay.clamp(0, 300),
          });
        }
      }
    }

    return {
      'enabled_event_types': enabledEventTypes.toList(),
      'notification_packages': notificationPackages.toList(),
      'notification_wildcard': notificationWildcard,
      'notification_include_ongoing': notificationIncludeOngoing,
      'notification_include_group_summary': notificationIncludeGroupSummary,
      'boot_triggers': bootTriggers,
      'routine_active_user_policies': policies,
      'has_active_triggers': hasTimeSchedules || enabledEventTypes.isNotEmpty,
    };
  }

  Future<void> _syncNativeTriggerIndex() async {
    await _routineService.init();
    final index = buildNativeTriggerIndex(_routineService.getAllRoutines());
    await _screenService.syncTriggerIndex(index);
  }

  /// Synchronize all routine alarms and native trigger subscriptions
  Future<void> syncAllSchedules() async {
    await _routineService.init();
    final routines = _routineService.getAllRoutines();
    bool hasActiveTriggers = false;

    for (final routine in routines) {
      await _scheduleRoutineTimeAlarmsOnly(routine);
      if (routine.isEnabled && routine.enabledTriggers.isNotEmpty) {
        hasActiveTriggers = true;
      }
    }

    await _screenService.syncTriggerIndex(buildNativeTriggerIndex(routines));

    if (hasActiveTriggers) {
      await _screenService.startBackgroundService();
    }
  }

  Future<void> _scheduleRoutineTimeAlarmsOnly(AutonomousRoutine routine) async {
    await _screenService.cancelRoutineAlarm(routine.id);
    if (!routine.isEnabled) return;

    final timeTriggers = routine.enabledTriggers
        .where((t) => BuiltinTriggerTypes.isTimeTrigger(t.type))
        .toList();
    for (final trigger in timeTriggers) {
      final delaySeconds = calculateNextDelayForTimeTrigger(trigger);
      await _screenService.scheduleRoutineAlarm(
        routineId: routine.id,
        triggerId: trigger.id,
        triggerType: trigger.type,
        delaySeconds: delaySeconds,
      );
      debugPrint(
        'Scheduled routine "${routine.name}" (${trigger.type}) in ${delaySeconds}s',
      );
    }
  }

  /// Schedule alarms and update native trigger index for a given routine
  Future<void> scheduleRoutine(AutonomousRoutine routine) async {
    await _scheduleRoutineTimeAlarmsOnly(routine);
    await _syncNativeTriggerIndex();
  }

  /// Cancel any scheduled alarms for a routine and update native trigger index
  Future<void> cancelRoutine(String routineId) async {
    await _screenService.cancelRoutineAlarm(routineId);
    await _syncNativeTriggerIndex();
  }

  /// Calculates seconds until the next execution for a time-based [RoutineTrigger]
  static int calculateNextDelayForTimeTrigger(
    RoutineTrigger trigger, [
    DateTime? now,
  ]) {
    return calculateNextTriggerDelaySeconds(
      RoutineSchedule.fromRoutineTrigger(trigger),
      now,
    );
  }

  /// Calculates seconds until the next execution based on schedule and active window
  static int calculateNextTriggerDelaySeconds(
    RoutineSchedule schedule, [
    DateTime? now,
  ]) {
    final current = now ?? DateTime.now();

    if (schedule.type == ScheduleType.interval) {
      if (schedule.isWithinActiveWindow(current)) {
        return schedule.intervalMinutes * 60;
      } else {
        final startHour = schedule.activeHourStart ?? 9;
        var nextActive = DateTime(
          current.year,
          current.month,
          current.day,
          startHour,
          0,
        );
        if (nextActive.isBefore(current)) {
          nextActive = nextActive.add(const Duration(days: 1));
        }
        final diff = nextActive.difference(current).inSeconds;
        return diff > 0 ? diff : schedule.intervalMinutes * 60;
      }
    } else {
      final targetHour = schedule.dailyHour ?? 9;
      final targetMin = schedule.dailyMinute ?? 0;
      var targetTime = DateTime(
        current.year,
        current.month,
        current.day,
        targetHour,
        targetMin,
      );
      if (targetTime.isBefore(current) || targetTime.isAtSameMomentAs(current)) {
        targetTime = targetTime.add(const Duration(days: 1));
      }
      return targetTime.difference(current).inSeconds;
    }
  }

  void _recordSeenEvent(String eventId) {
    _seenEventIds.add(eventId);
    _seenEventIdOrder.add(eventId);
    if (_seenEventIdOrder.length > 200) {
      final oldest = _seenEventIdOrder.removeAt(0);
      _seenEventIds.remove(oldest);
    }
  }

  /// Evaluates an incoming native or simulated [TriggerEvent] against all
  /// enabled routines, applying filters, active windows, cooldowns, and queue policies.
  /// Returns IDs of routines enqueued.
  Future<List<String>> handleTriggerEvent(TriggerEvent event) async {
    if (event.triggerType.isEmpty) return const [];
    if (_seenEventIds.contains(event.eventId)) return const [];
    _recordSeenEvent(event.eventId);

    await _routineService.init();
    final routines = _routineService.getAllRoutines();
    final now = _now();
    final registry = TriggerRegistry();
    final queue = TaskQueueService();
    final triggeredRoutineIds = <String>[];

    for (final routine in routines) {
      if (!routine.isEnabled) continue;

      for (final trigger in routine.enabledTriggers) {
        if (!registry.matches(trigger, event)) continue;
        if (!trigger.isWithinActiveWindow(now)) continue;

        final cooldownKey = '${routine.id}::${trigger.id}';
        final lastFired = _lastTriggeredAt[cooldownKey];
        if (trigger.cooldownSeconds > 0 && lastFired != null) {
          if (now.difference(lastFired).inSeconds < trigger.cooldownSeconds) {
            continue;
          }
        }

        final routineBusy = queue.activeTask?.routineId == routine.id ||
            queue.queuedTasks.any((q) => q.routineId == routine.id);

        if (trigger.queuePolicy == TriggerQueuePolicy.skipIfQueuedOrRunning &&
            routineBusy) {
          continue;
        }
        if (trigger.queuePolicy == TriggerQueuePolicy.replacePending) {
          queue.cancelQueuedTasksForRoutine(routine.id);
        }

        _lastTriggeredAt[cooldownKey] = now;
        triggeredRoutineIds.add(routine.id);
        unawaited(_enqueueRoutineNow(
          routine,
          isManual: false,
          triggerType: event.triggerType,
          triggerPayload: event.payload,
          source: BuiltinTriggerTypes.isTimeTrigger(event.triggerType)
              ? QueuedTaskSource.routineScheduled
              : QueuedTaskSource.externalTrigger,
        ));
        break; // OR semantics: match at most once per routine per event
      }
    }

    return triggeredRoutineIds;
  }

  /// Enqueues execution of a routine onto [TaskQueueService] (called by AlarmManager,
  /// manual run, Telegram, or event triggers).
  Future<String> triggerRoutine(
    String routineId, {
    bool isManual = false,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
    QueuedTaskSource? source,
    void Function(int position)? onQueued,
  }) async {
    await _routineService.init();
    final routine = _routineService.getRoutineById(routineId);
    if (routine == null) return 'Routine not found';

    return await _enqueueRoutineNow(
      routine,
      isManual: isManual,
      triggerType: triggerType,
      triggerPayload: triggerPayload,
      source: source,
      onQueued: onQueued,
    );
  }

  Future<String> _enqueueRoutineNow(
    AutonomousRoutine routine, {
    bool isManual = false,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
    QueuedTaskSource? source,
    void Function(int position)? onQueued,
  }) {
    final effectiveType = triggerType ?? (isManual ? 'manual' : 'timer');
    final effectiveSource = source ??
        (isManual
            ? QueuedTaskSource.routineManual
            : (!BuiltinTriggerTypes.isTimeTrigger(effectiveType) &&
                    effectiveType != 'timer'
                ? QueuedTaskSource.externalTrigger
                : QueuedTaskSource.routineScheduled));

    final priorityRank = effectiveSource.isAutomatedRoutine
        ? _routineService.getPriorityRank(routine.id)
        : null;

    VoidCallback? perRunCancel;
    return TaskQueueService().enqueue(
      title: routine.name,
      source: effectiveSource,
      routineId: routine.id,
      priorityRank: priorityRank,
      triggerType: effectiveType,
      triggerPayload: triggerPayload,
      onQueued: onQueued,
      onCancel: () {
        if (perRunCancel != null) {
          perRunCancel!();
        } else {
          onCancelExecutionCallback?.call();
        }
      },
      execute: () => _executeQueuedRoutine(
        routine,
        isManual: isManual,
        triggerType: effectiveType,
        triggerPayload: triggerPayload,
        onBindRunCancel: (fn) => perRunCancel = fn,
      ),
    );
  }

  /// Forwards structured step progress to Telegram when triggered by an
  /// automated trigger or Telegram `/run` command.
  void emitRoutineProgress(
    AutonomousRoutine routine,
    RoutineProgressUpdate update,
  ) {
    final runCtx = _currentZoneRunContext;
    if (runCtx != null && runCtx.isManual && runCtx.triggerType != 'telegram') {
      return;
    }
    final latestRoutine = _routineService.getRoutineById(routine.id) ?? routine;
    if (latestRoutine.telegramNotifyLevel == RoutineTelegramNotifyLevel.off) {
      return;
    }
    unawaited(TelegramService.notifyRoutineProgress(
      routine: latestRoutine,
      update: update,
      triggerType: runCtx?.triggerType,
      triggerPayload: runCtx?.triggerPayload,
    ));
  }

  /// Suspends the current routine execution around a blocking HITL wait,
  /// releasing keep-awake locks & screen slot and cleanly restoring state on
  /// resume.
  Future<HumanInputResponse> suspendCurrentRunForHitl({
    required AutonomousRoutine routine,
    required HumanInputRequest request,
    required Future<HumanInputResponse> Function() waitFn,
    required bool isInAppChannel,
    Future<void> Function()? onUnlockIfStillLocked,
    Future<void> Function(String? preYieldPackage)? onAfterInAppResume,
  }) async {
    final runCtx = _currentZoneRunContext;
    final runId = runCtx?.runId;
    String? preYieldPackage;
    if (isInAppChannel) {
      preYieldPackage = await _screenService.getCurrentPackage();
    }

    final expiresAt = DateTime.now().add(request.timeout);

    return await TaskQueueService().awaitWhileYieldingScreen<HumanInputResponse>(
      waitingReason: 'Waiting for human reply',
      checkpointId: request.id,
      expiresAt: expiresAt,
      hitlQuestion: request.question,
      hitlOrigin: isInAppChannel ? 'in_app' : 'telegram',
      onCancelWaiting: runCtx?.onCancel ?? onCancelExecutionCallback,
      onCancelledFallback: () => HumanInputResponse.cancelled(
        channel: isInAppChannel ? 'in_app' : 'telegram',
      ),
      onYielded: () async {
        if (runId != null && _activeRuns.containsKey(runId)) {
          _activeRuns[runId]!.isSuspended = true;
        }
        await _screenService.setTaskKeepAwake(false, owner: 'routine_executor');
        await _screenService.setTaskKeepAwake(
          false,
          owner: 'routine_scheduler',
        );
        if (!TaskQueueService().isBusy) {
          await _screenService.setKeepScreenOn(false);
          await _screenService.stopExecutionMode(returnToListener: true);
        }
      },
      waitFn: waitFn,
      onResuming: (response) async {
        if (runId != null && _activeRuns.containsKey(runId)) {
          _activeRuns[runId]!.isSuspended = false;
        }
        if (response.cancelled) return;

        // Re-check active-user policy before taking screen focus back after a
        // remote Telegram HITL wait.
        final isAutomated =
            !(runCtx?.isManual ?? false) && !isInAppChannel;
        if (isAutomated &&
            routine.activeUserPolicy != RoutineActiveUserPolicy.runImmediately) {
          final userActive =
              await _screenService.isUserInteracting(windowMs: 30000);
          if (userActive &&
              routine.activeUserPolicy == RoutineActiveUserPolicy.skip) {
            runCtx?.onCancel?.call();
            return;
          }
          if (userActive &&
              routine.activeUserPolicy == RoutineActiveUserPolicy.postpone5m) {
            if (routine.telegramNotifyLevel.allowsHitl) {
              unawaited(
                TelegramService.notifyHitlResumed(
                  routineName: routine.name,
                  message:
                      '⏳ User is active on phone; waiting briefly before resuming "${routine.name}"...',
                ),
              );
            }
            for (int i = 0; i < 6; i++) {
              await Future<void>.delayed(const Duration(seconds: 5));
              if (!await _screenService.isUserInteracting(windowMs: 15000)) {
                break;
              }
            }
          }
        }

        await _screenService.setKeepScreenOn(true);
        await _screenService.setTaskKeepAwake(true, owner: 'routine_scheduler');
        await _screenService.setTaskKeepAwake(true, owner: 'routine_executor');
        final isInteractive = await _screenService.isScreenInteractive();
        final isLocked = await _screenService.isKeyguardLocked();
        if (!isInteractive || isLocked) {
          await _screenService.wakeScreen();
          await _screenService.dismissKeyguard();
          await Future<void>.delayed(const Duration(milliseconds: 500));
          if (onUnlockIfStillLocked != null &&
              await _screenService.isKeyguardLocked()) {
            await onUnlockIfStillLocked();
          }
        }
        await _screenService.startExecutionMode('Resuming: ${routine.name}');

        if (isInAppChannel && onAfterInAppResume != null) {
          await onAfterInAppResume(preYieldPackage);
        }

        if (!isInAppChannel && routine.telegramNotifyLevel.allowsHitl) {
          unawaited(
            TelegramService.notifyHitlResumed(
              routineName: routine.name,
            ),
          );
        }
      },
    );
  }

  Future<String> _executeQueuedRoutine(
    AutonomousRoutine routine, {
    bool isManual = false,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
    void Function(VoidCallback cancelFn)? onBindRunCancel,
  }) async {
    // 1. Active-user gating right before taking screen focus for automated triggers
    if (!isManual) {
      final userActive = await _screenService.isUserInteracting(windowMs: 30000);
      if (userActive) {
        switch (routine.activeUserPolicy) {
          case RoutineActiveUserPolicy.postpone5m:
            debugPrint(
              'User actively using device. Postponing routine "${routine.name}" by 5 minutes',
            );
            await _routineService.recordRunResult(
              routine.id,
              status: 'postponed',
              failureReason: 'Postponed due to active user interaction',
            );
            if (routine.telegramNotifyLevel.sendsStatusSummary) {
              unawaited(TelegramService.notifyRoutineActivity(
                routineName: routine.name,
                event: 'postponed',
                notifyLevel: routine.telegramNotifyLevel,
                reason: 'User is actively interacting with the device',
                triggerType: triggerType,
                triggerPayload: triggerPayload,
              ));
            }
            await _screenService.scheduleRoutineAlarm(
              routineId: routine.id,
              delaySeconds: 300,
              triggerType: triggerType,
              triggerPayloadJson:
                  triggerPayload != null ? jsonEncode(triggerPayload) : null,
            );
            return 'Postponed';

          case RoutineActiveUserPolicy.skip:
            debugPrint(
              'User actively using device. Skipping routine "${routine.name}" per activeUserPolicy',
            );
            await _routineService.recordRunResult(
              routine.id,
              status: 'skipped',
              failureReason: 'Skipped due to active user interaction',
            );
            return 'Skipped (user active)';

          case RoutineActiveUserPolicy.runImmediately:
            break;
        }
      }
    }

    if (!isManual && routine.telegramNotifyLevel.sendsStatusSummary) {
      unawaited(TelegramService.notifyRoutineActivity(
        routineName: routine.name,
        event: 'triggered',
        notifyLevel: routine.telegramNotifyLevel,
        goalPrompt: routine.goalPrompt,
        triggerType: triggerType,
        triggerPayload: triggerPayload,
      ));
    }

    final runId =
        'run_${DateTime.now().microsecondsSinceEpoch}_${++_runSequence}';
    final runCtx = _RoutineRunContext(
      runId: runId,
      routineId: routine.id,
      isManual: isManual,
      triggerType: triggerType,
      triggerPayload: triggerPayload,
    );
    _activeRuns[runId] = runCtx;
    _latestRunId = runId;
    onBindRunCancel?.call(() {
      if (runCtx.onCancel != null) {
        runCtx.onCancel!();
      } else {
        onCancelExecutionCallback?.call();
      }
    });

    bool wasLockedInitially = false;
    bool executionStarted = false;

    try {
      executionStarted = true;
      // 2. Keep screen on while executing and check lockscreen state
      await _screenService.setKeepScreenOn(true);
      await _screenService.setTaskKeepAwake(true, owner: 'routine_scheduler');
      wasLockedInitially = await _screenService.isKeyguardLocked();

      // 3. Wake screen if display is off
      final isInteractive = await _screenService.isScreenInteractive();
      if (!isInteractive || wasLockedInitially) {
        await _screenService.wakeScreen();
        await _screenService.dismissKeyguard();
        await Future.delayed(const Duration(milliseconds: 500));
      }

      // 4. Start native Foreground Service with ongoing notification & Emergency Stop
      await _screenService.startExecutionMode('Executing: ${routine.name}');

      // 5. Run the actual loop via callback inside isolated run zone
      final wasEnabledBeforeRun =
          (_routineService.getRoutineById(routine.id) ?? routine).isEnabled;
      String result = 'Executed';
      await runZoned<Future<void>>(
        () async {
          if (onExecuteRoutineWithTriggerCallback != null) {
            result = await onExecuteRoutineWithTriggerCallback!(
              routine,
              wasLockedInitially: wasLockedInitially,
              triggerType: triggerType,
              triggerPayload: triggerPayload,
            );
          } else if (onExecuteRoutineCallback != null) {
            result = await onExecuteRoutineCallback!(
              routine,
              wasLockedInitially: wasLockedInitially,
            );
          }
        },
        zoneValues: {_routineRunZoneKey: runId},
      );

      final explicitOutcome =
          runCtx.lastOutcomeStatus ?? onGetLastRoutineOutcomeCallback?.call();
      final outcomeStatus = classifyExecutionOutcome(
        result,
        explicitOutcome: explicitOutcome,
      );
      final isSuccess =
          outcomeStatus == 'success' || outcomeStatus == 'max_steps';

      await _routineService.recordRunResult(
        routine.id,
        status: outcomeStatus,
        failureReason: isSuccess ? null : result,
        allowAutoPause: !isManual,
      );

      final updatedRoutine = _routineService.getRoutineById(routine.id);
      final wasAutoPaused =
          wasEnabledBeforeRun && updatedRoutine != null && !updatedRoutine.isEnabled;

      final effectiveNotifyLevel =
          (updatedRoutine ?? routine).telegramNotifyLevel;
      if (!isManual && effectiveNotifyLevel.sendsStatusSummary) {
        final telegramEvent = outcomeStatus == 'cancelled'
            ? 'cancelled'
            : (isSuccess ? 'completed' : 'failed');
        unawaited(TelegramService.notifyRoutineActivity(
          routineName: routine.name,
          event: telegramEvent,
          notifyLevel: effectiveNotifyLevel,
          result: result,
          reason: outcomeStatus == 'cancelled' ? result : null,
          triggerType: triggerType,
          triggerPayload: triggerPayload,
        ));
        if (wasAutoPaused) {
          unawaited(TelegramService.notifyRoutineActivity(
            routineName: routine.name,
            event: 'paused',
            notifyLevel: effectiveNotifyLevel,
            reason:
                'Paused automatically after ${updatedRoutine.consecutiveFailures} consecutive failures. Last result: $result',
            triggerType: triggerType,
            triggerPayload: triggerPayload,
          ));
        }
      }

      return result;
    } catch (e) {
      debugPrint('Error executing routine ${routine.name}: $e');
      final wasEnabledBeforeRun =
          (_routineService.getRoutineById(routine.id) ?? routine).isEnabled;
      await _routineService.recordRunResult(
        routine.id,
        status: 'failed',
        failureReason: e.toString(),
        allowAutoPause: !isManual,
      );
      final updatedRoutine = _routineService.getRoutineById(routine.id);
      final wasAutoPaused =
          wasEnabledBeforeRun && updatedRoutine != null && !updatedRoutine.isEnabled;
      final effectiveNotifyLevel =
          (updatedRoutine ?? routine).telegramNotifyLevel;
      if (!isManual && effectiveNotifyLevel.sendsStatusSummary) {
        unawaited(TelegramService.notifyRoutineActivity(
          routineName: routine.name,
          event: 'failed',
          notifyLevel: effectiveNotifyLevel,
          reason: e.toString(),
          triggerType: triggerType,
          triggerPayload: triggerPayload,
        ));
        if (wasAutoPaused) {
          unawaited(TelegramService.notifyRoutineActivity(
            routineName: routine.name,
            event: 'paused',
            notifyLevel: effectiveNotifyLevel,
            reason:
                'Paused automatically after ${updatedRoutine.consecutiveFailures} consecutive failures: $e',
            triggerType: triggerType,
            triggerPayload: triggerPayload,
          ));
        }
      }
      return 'Error: $e';
    } finally {
      _activeRuns.remove(runId);
      if (_latestRunId == runId) {
        _latestRunId = _activeRuns.keys.isNotEmpty ? _activeRuns.keys.last : null;
      }

      // 6. Release keep-awake locks immediately upon completion. Defer
      //    screen/FGS/navigation teardown only if another queued task is
      //    immediately taking over once this slot finishes.
      if (executionStarted) {
        await _screenService.setTaskKeepAwake(false, owner: 'routine_executor');
        await _screenService.setTaskKeepAwake(false, owner: 'routine_scheduler');

        if (!TaskQueueService().isBusyBeyondCurrentTask) {
          final effectiveWasLocked =
              wasLockedInitially || _deferredWasLockedInitially;
          _deferredWasLockedInitially = false;
          await _screenService.setKeepScreenOn(false);
          await _screenService.stopExecutionMode(returnToListener: true);
          await _screenService.releaseWakeLock();
          await _screenService.updateStopOverlayState(
            visible: false,
            queuedCount: 0,
          );

          final currentlyLocked = await _screenService.isKeyguardLocked();
          final shouldReturnHome =
              !isManual || triggerType == 'telegram' || effectiveWasLocked;
          if (shouldReturnHome && !currentlyLocked) {
            try {
              final hasAccessibility = await _screenService.isServiceRunning();
              if (hasAccessibility) {
                await _screenService.pressHome();
              } else {
                await _screenService.moveTaskToBack();
              }
              if (effectiveWasLocked) {
                await Future.delayed(const Duration(milliseconds: 600));
                await _screenService.lockScreen();
                await Future.delayed(const Duration(milliseconds: 300));
              }
            } catch (_) {}
          }
          await _screenService.setShowWhenLocked(true);
        } else if (wasLockedInitially) {
          _deferredWasLockedInitially = true;
        }
      }

      // 8. Reschedule next recurring interval & sync trigger index (reflecting auto-pause if any)
      final latestRoutine = _routineService.getRoutineById(routine.id) ?? routine;
      await scheduleRoutine(latestRoutine);
    }
  }

  /// Emergency cancel currently active routine (and optionally clear the queue).
  void cancelActiveRoutine({bool clearQueue = false}) {
    final hadNonSuspended = _activeRuns.values.any((r) => !r.isSuspended);
    if (clearQueue) {
      TaskQueueService().cancelAll();
    } else {
      TaskQueueService().cancelCurrent();
    }
    if (hadNonSuspended) {
      for (final ctx in _activeRuns.values.where((r) => !r.isSuspended).toList()) {
        if (ctx.onCancel != null) {
          ctx.onCancel!();
        } else {
          onCancelExecutionCallback?.call();
        }
      }
    }
    if (!TaskQueueService().isBusy) {
      unawaited(
        _screenService.setTaskKeepAwake(false, owner: 'routine_scheduler'),
      );
      unawaited(_screenService.stopExecutionMode(returnToListener: true));
    }
  }

  /// Maps an execution return string (and optional structured [explicitOutcome]
  /// from [TaskExecutor.lastRoutineOutcomeStatus]) into a canonical routine run
  /// status without misclassifying free-form LLM summaries that happen to
  /// contain words like "failed" or "cancelled".
  @visibleForTesting
  static String classifyExecutionOutcome(
    String result, {
    String? explicitOutcome,
  }) {
    if (explicitOutcome != null && explicitOutcome.trim().isNotEmpty) {
      return explicitOutcome.trim().toLowerCase();
    }
    final lower = result.trim().toLowerCase();
    if (lower == 'cancelled' ||
        lower == 'routine cancelled.' ||
        lower.startsWith('routine cancelled') ||
        lower == 'task cancelled.' ||
        lower.startsWith('task cancelled')) {
      return 'cancelled';
    }
    if (lower == 'max steps reached.') {
      return 'max_steps';
    }
    if (lower == 'timeout' || lower.startsWith('routine timeout reached')) {
      return 'timeout';
    }
    if (lower == 'failed' ||
        lower.startsWith('failed:') ||
        lower.startsWith('error:') ||
        lower.startsWith('accessibility service is not enabled')) {
      return 'failed';
    }
    return 'success';
  }
}
