import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/autonomous_routine.dart';
import '../models/routine_trigger.dart';
import 'task_queue_service.dart';

class RoutineService {
  static final RoutineService _instance = RoutineService._internal();
  factory RoutineService() => _instance;
  RoutineService._internal();

  List<AutonomousRoutine> _routines = [];
  bool _isLoaded = false;
  bool _skipDiskIoForTest = false;
  Future<Directory> Function()? _directoryProvider;
  final ValueNotifier<int> routinesChangedNotifier = ValueNotifier(0);

  @visibleForTesting
  void configureForTest({
    List<AutonomousRoutine>? initialRoutines,
    Future<Directory> Function()? directoryProvider,
    bool skipDiskIo = false,
    bool isLoaded = true,
  }) {
    _routines = initialRoutines != null ? List.from(initialRoutines) : [];
    _directoryProvider = directoryProvider;
    _skipDiskIoForTest = skipDiskIo;
    _isLoaded = isLoaded;
    routinesChangedNotifier.value++;
  }

  Future<File> get _localFile async {
    final directory = _directoryProvider != null
        ? await _directoryProvider!()
        : await getApplicationDocumentsDirectory();
    return File('${directory.path}/autonomous_routines.json');
  }

  Future<void> init() async {
    if (_isLoaded) return;
    try {
      final file = await _localFile;
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.trim().isNotEmpty) {
          final decoded = jsonDecode(content) as List;
          _routines = decoded
              .map((item) =>
                  AutonomousRoutine.fromJson(item as Map<String, dynamic>))
              .toList();
        }
      }
    } catch (e) {
      debugPrint('Error loading routines: $e');
    }

    if (_routines.isEmpty) {
      _routines = _getDefaultRoutines();
      await _saveAll();
    } else {
      // Heal previously persisted routines that were manually re-enabled while
      // carrying stale consecutiveFailures at/above the auto-pause threshold.
      bool healed = false;
      for (int i = 0; i < _routines.length; i++) {
        final r = _routines[i];
        final threshold = r.guardrails.pauseOnConsecutiveFailures;
        if (r.isEnabled && threshold > 0 && r.consecutiveFailures >= threshold) {
          _routines[i] = r.copyWith(
            consecutiveFailures: 0,
            clearLastFailureReason: true,
          );
          healed = true;
        }
      }
      if (healed) {
        await _saveAll();
      }
    }

    _isLoaded = true;
    routinesChangedNotifier.value++;
  }

  List<AutonomousRoutine> getAllRoutines() {
    return List.unmodifiable(_routines);
  }

  List<AutonomousRoutine> getActiveRoutines() {
    return _routines.where((r) => r.isEnabled).toList();
  }

  AutonomousRoutine? getRoutineById(String id) {
    for (final r in _routines) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// Returns the 0-based global sequence priority index (`0` = `#1`, highest)
  /// for [routineId], or `null` if not found.
  int? getPriorityRank(String routineId) {
    for (int i = 0; i < _routines.length; i++) {
      if (_routines[i].id == routineId) return i;
    }
    return null;
  }

  Map<String, int> _buildRankMap() => {
        for (int i = 0; i < _routines.length; i++) _routines[i].id: i,
      };

  void _syncQueuePriorities() {
    TaskQueueService().reprioritizePendingRoutines(_buildRankMap());
  }

  /// Reorders routines atomically to match [orderedIds] (`0` = highest priority).
  /// Any routine created concurrently that is absent from [orderedIds] is
  /// preserved at the end; deleted IDs are ignored safely.
  Future<void> reorderRoutines(List<String> orderedIds) async {
    await init();
    if (_routines.length <= 1) return;

    final byId = {for (final r in _routines) r.id: r};
    final reordered = <AutonomousRoutine>[];
    final seen = <String>{};

    for (final id in orderedIds) {
      final routine = byId[id];
      if (routine != null && seen.add(id)) {
        reordered.add(routine);
      }
    }
    for (final r in _routines) {
      if (seen.add(r.id)) {
        reordered.add(r);
      }
    }

    bool changed = reordered.length != _routines.length;
    if (!changed) {
      for (int i = 0; i < _routines.length; i++) {
        if (_routines[i].id != reordered[i].id) {
          changed = true;
          break;
        }
      }
    }
    if (!changed) return;

    _routines = reordered;
    await _saveAll();
    _syncQueuePriorities();
    routinesChangedNotifier.value++;
  }

  List<AutonomousRoutine> findReferencingPersona(String personaId) {
    return _routines.where((r) => r.personaId == personaId).toList();
  }

  List<AutonomousRoutine> findReferencingSkill(String skillId) {
    return _routines.where((r) => r.unlockSkillId == skillId).toList();
  }

  Future<void> saveRoutine(AutonomousRoutine routine) async {
    await init();
    final idx = _routines.indexWhere((r) => r.id == routine.id);
    final existing = idx >= 0 ? _routines[idx] : null;
    final threshold = routine.guardrails.pauseOnConsecutiveFailures;
    final reEnabledOrStale = routine.isEnabled &&
        ((existing != null && !existing.isEnabled) ||
            (threshold > 0 && routine.consecutiveFailures >= threshold));
    final normalized = reEnabledOrStale
        ? routine.copyWith(
            consecutiveFailures: 0,
            clearLastFailureReason: true,
          )
        : routine;
    if (idx >= 0) {
      _routines[idx] = normalized;
    } else {
      _routines.add(normalized);
      _syncQueuePriorities();
    }
    await _saveAll();
    routinesChangedNotifier.value++;
  }

  Future<void> deleteRoutine(String id) async {
    await init();
    _routines.removeWhere((r) => r.id == id);
    await _saveAll();
    _syncQueuePriorities();
    routinesChangedNotifier.value++;
  }

  Future<void> toggleRoutine(String id, bool isEnabled) async {
    await init();
    final idx = _routines.indexWhere((r) => r.id == id);
    if (idx >= 0) {
      _routines[idx] = _routines[idx].copyWith(
        isEnabled: isEnabled,
        consecutiveFailures: isEnabled ? 0 : null,
        clearLastFailureReason: isEnabled,
      );
      await _saveAll();
      routinesChangedNotifier.value++;
    }
  }

  Future<void> recordRunResult(
    String id, {
    required String status,
    String? failureReason,
    bool allowAutoPause = true,
  }) async {
    await init();
    final idx = _routines.indexWhere((r) => r.id == id);
    if (idx >= 0) {
      final routine = _routines[idx];
      final isNeutral = status == 'postponed' ||
          status == 'skipped' ||
          status == 'cancelled' ||
          status == 'max_steps' ||
          status == 'hitl_timeout';
      final isSuccess = status == 'success';
      final threshold = routine.guardrails.pauseOnConsecutiveFailures;

      final int newFailures;
      if (isSuccess) {
        newFailures = 0;
      } else if (isNeutral || !allowAutoPause) {
        newFailures = routine.consecutiveFailures;
      } else {
        newFailures = routine.consecutiveFailures + 1;
      }

      final shouldPause = allowAutoPause &&
          !isNeutral &&
          !isSuccess &&
          threshold > 0 &&
          newFailures >= threshold;

      _routines[idx] = routine.copyWith(
        lastRunTime: DateTime.now(),
        lastRunStatus: status,
        consecutiveFailures: newFailures,
        lastFailureReason: failureReason,
        clearLastFailureReason: isSuccess,
        isEnabled: shouldPause ? false : routine.isEnabled,
      );
      await _saveAll();
      routinesChangedNotifier.value++;
    }
  }

  Future<void> applyImportedRoutines(
    List<AutonomousRoutine> importedRoutines,
  ) async {
    await init();
    for (final routine in importedRoutines) {
      final existingIdx = _routines.indexWhere((r) => r.id == routine.id);
      if (existingIdx >= 0) {
        _routines[existingIdx] = routine;
      } else {
        _routines.add(routine);
      }
    }
    await _saveAll();
    _syncQueuePriorities();
    routinesChangedNotifier.value++;
  }

  Future<void> _saveAll() async {
    if (_skipDiskIoForTest) return;
    try {
      final file = await _localFile;
      final jsonStr = jsonEncode(_routines.map((r) => r.toJson()).toList());
      await file.writeAsString(jsonStr);
    } catch (e) {
      debugPrint('Error saving routines: $e');
    }
  }

  List<AutonomousRoutine> _getDefaultRoutines() {
    return [
      const AutonomousRoutine(
        id: 'whatsapp_auto_responder',
        name: 'WhatsApp Unread Checker & Auto-Responder',
        description:
            'Periodically checks WhatsApp for unread messages and replies politely according to persona instructions.',
        personaId: 'general_assistant',
        goalPrompt:
            'Open WhatsApp. Look for chats with unread messages. Open each unread chat, read the recent message, and reply politely if a response is expected. Do not reply to messages you have already responded to. Return to the chat list when done.',
        successCriteria:
            'All unread messages evaluated and handled, and WhatsApp navigated back to the chat list or home screen.',
        executionMode: RoutineExecutionMode.autonomous,
        triggers: [
          RoutineTrigger(
            id: 'default_whatsapp_interval',
            type: BuiltinTriggerTypes.timeInterval,
            isEnabled: false,
            activeHourStart: 9,
            activeHourEnd: 21,
            cooldownSeconds: 0,
            queuePolicy: TriggerQueuePolicy.allowStack,
            config: {'interval_minutes': 30},
          ),
        ],
        guardrails: RoutineGuardrails(
          maxStepsPerRun: 12,
          maxDurationSeconds: 180,
          pauseOnConsecutiveFailures: 3,
        ),
        isEnabled: false,
      ),
    ];
  }
}
