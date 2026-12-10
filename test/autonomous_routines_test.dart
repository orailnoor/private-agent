import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/models/autonomous_routine.dart';
import 'package:private_agent/models/routine_ledger_entry.dart';
import 'package:private_agent/services/hitl_settings_service.dart';
import 'package:private_agent/services/routine_scheduler_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/task_queue_service.dart';

void main() {
  group('AutonomousRoutine & Schedule Models', () {
    test('Serializes and deserializes AutonomousRoutine with schedule and guardrails', () {
      const routine = AutonomousRoutine(
        id: 'whatsapp_test_1',
        name: 'WhatsApp Auto-Responder',
        description: 'Auto-reply to unread WhatsApp messages',
        personaId: 'personal_assistant',
        unlockSkillId: 'skill_unlock_phone',
        goalPrompt: 'Check unread messages and reply politely.',
        successCriteria: 'All unread messages replied to and returned to chat list.',
        executionMode: RoutineExecutionMode.supervised,
        schedule: RoutineSchedule(
          type: ScheduleType.interval,
          intervalMinutes: 15,
          activeHourStart: 9,
          activeHourEnd: 21,
          isEnabled: true,
        ),
        guardrails: RoutineGuardrails(
          maxStepsPerRun: 12,
          maxDurationSeconds: 240,
          pauseOnConsecutiveFailures: 4,
        ),
        isEnabled: true,
      );

      final jsonMap = routine.toJson();
      final roundtrip = AutonomousRoutine.fromJson(jsonMap);

      expect(roundtrip.id, 'whatsapp_test_1');
      expect(roundtrip.name, 'WhatsApp Auto-Responder');
      expect(roundtrip.personaId, 'personal_assistant');
      expect(roundtrip.unlockSkillId, 'skill_unlock_phone');
      expect(roundtrip.executionMode, RoutineExecutionMode.supervised);
      expect(roundtrip.schedule.intervalMinutes, 15);
      expect(roundtrip.schedule.activeHourStart, 9);
      expect(roundtrip.schedule.activeHourEnd, 21);
      expect(roundtrip.guardrails.maxStepsPerRun, 12);
      expect(roundtrip.guardrails.maxDurationSeconds, 240);
      expect(roundtrip.guardrails.pauseOnConsecutiveFailures, 4);
      expect(roundtrip.isEnabled, isTrue);
    });

    test('RoutineGuardrails supports up to 100 steps and 60 minutes (3600s) and clamps bounds', () {
      final high = RoutineGuardrails.fromJson({
        'max_steps_per_run': 100,
        'max_duration_seconds': 3600,
        'pause_on_consecutive_failures': 3,
      });
      expect(high.maxStepsPerRun, 100);
      expect(high.maxDurationSeconds, 3600);

      final clampedOverflow = RoutineGuardrails.fromJson({
        'max_steps_per_run': 500,
        'max_duration_seconds': 9999,
      });
      expect(clampedOverflow.maxStepsPerRun, 100);
      expect(clampedOverflow.maxDurationSeconds, 3600);

      final clampedUnderflow = RoutineGuardrails.fromJson({
        'max_steps_per_run': 0,
        'max_duration_seconds': 10,
      });
      expect(clampedUnderflow.maxStepsPerRun, 1);
      expect(clampedUnderflow.maxDurationSeconds, 60);
    });

    test('RoutineSchedule.isWithinActiveWindow correctly evaluates time boundaries', () {
      const schedule = RoutineSchedule(
        activeHourStart: 9,
        activeHourEnd: 18,
      );

      final inside = DateTime(2026, 11, 15, 14, 30); // 2:30 PM
      final before = DateTime(2026, 11, 15, 8, 45); // 8:45 AM
      final after = DateTime(2026, 11, 15, 19, 0); // 7:00 PM

      expect(schedule.isWithinActiveWindow(inside), isTrue);
      expect(schedule.isWithinActiveWindow(before), isFalse);
      expect(schedule.isWithinActiveWindow(after), isFalse);
    });

    test('RoutineService.recordRunResult treats postponed/skipped neutrally without tripping failure pause', () async {
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'neutral_test',
            name: 'Neutral Status Routine',
            description: 'Should stay enabled when postponed or skipped',
            personaId: 'general_assistant',
            goalPrompt: 'Check',
            successCriteria: 'Done',
            guardrails: RoutineGuardrails(pauseOnConsecutiveFailures: 2),
          ),
        ],
        skipDiskIo: true,
      );

      await RoutineService().recordRunResult('neutral_test', status: 'postponed');
      await RoutineService().recordRunResult('neutral_test', status: 'skipped');
      await RoutineService().recordRunResult('neutral_test', status: 'cancelled');
      await RoutineService().recordRunResult('neutral_test', status: 'max_steps');
      final routine = RoutineService().getRoutineById('neutral_test')!;
      expect(routine.consecutiveFailures, 0);
      expect(routine.isEnabled, isTrue);
      expect(routine.lastRunStatus, 'max_steps');
    });

    test('RoutineService.toggleRoutine resets consecutiveFailures when re-enabled and allowAutoPause=false preserves active state', () async {
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 're_enable_test',
            name: 'Re-enable Reset Routine',
            description: 'Should not immediately re-pause after being enabled again',
            personaId: 'general_assistant',
            goalPrompt: 'Check WhatsApp',
            successCriteria: 'Done',
            isEnabled: false,
            consecutiveFailures: 3,
            lastRunStatus: 'failed',
            lastFailureReason: 'Old error',
            guardrails: RoutineGuardrails(pauseOnConsecutiveFailures: 3),
          ),
        ],
        skipDiskIo: true,
      );

      // Re-enabling must clear stale failure counter and failure reason
      await RoutineService().toggleRoutine('re_enable_test', true);
      var routine = RoutineService().getRoutineById('re_enable_test')!;
      expect(routine.isEnabled, isTrue);
      expect(routine.consecutiveFailures, 0);
      expect(routine.lastFailureReason, isNull);

      // Manual runs (allowAutoPause: false) must never disable or bump auto-pause counter
      for (int i = 0; i < 4; i++) {
        await RoutineService().recordRunResult(
          're_enable_test',
          status: 'failed',
          failureReason: 'Manual test failed',
          allowAutoPause: false,
        );
      }
      routine = RoutineService().getRoutineById('re_enable_test')!;
      expect(routine.isEnabled, isTrue);
      expect(routine.consecutiveFailures, 0);
      expect(routine.lastRunStatus, 'failed');

      // Only 3 genuine automated failures should auto-pause
      await RoutineService().recordRunResult('re_enable_test', status: 'failed');
      await RoutineService().recordRunResult('re_enable_test', status: 'failed');
      routine = RoutineService().getRoutineById('re_enable_test')!;
      expect(routine.isEnabled, isTrue);
      expect(routine.consecutiveFailures, 2);

      await RoutineService().recordRunResult('re_enable_test', status: 'failed');
      routine = RoutineService().getRoutineById('re_enable_test')!;
      expect(routine.isEnabled, isFalse);
      expect(routine.consecutiveFailures, 3);
    });

    test('RoutineTelegramNotifyLevel serializes, defaults safely, and updates via copyWith', () {
      final legacy = AutonomousRoutine.fromJson({
        'id': 'legacy_notify',
        'name': 'Legacy Notify',
        'description': '',
        'persona_id': 'general_assistant',
        'goal_prompt': 'Check inbox',
        'success_criteria': 'Done',
      });
      expect(legacy.telegramNotifyLevel, RoutineTelegramNotifyLevel.basic);

      final invalid = AutonomousRoutine.fromJson({
        'id': 'invalid_notify',
        'name': 'Invalid Notify',
        'description': '',
        'persona_id': 'general_assistant',
        'goal_prompt': 'Check inbox',
        'success_criteria': 'Done',
        'telegram_notify_level': 'unknown_value',
      });
      expect(invalid.telegramNotifyLevel, RoutineTelegramNotifyLevel.basic);

      for (final level in RoutineTelegramNotifyLevel.values) {
        final updated = legacy.copyWith(telegramNotifyLevel: level);
        final jsonMap = updated.toJson();
        expect(jsonMap['telegram_notify_level'], level.name);
        final roundtrip = AutonomousRoutine.fromJson(jsonMap);
        expect(roundtrip.telegramNotifyLevel, level);
      }
    });

    test('calculateNextTriggerDelaySeconds returns interval seconds when within window', () {
      const schedule = RoutineSchedule(
        type: ScheduleType.interval,
        intervalMinutes: 20,
        activeHourStart: 8,
        activeHourEnd: 20,
      );

      final now = DateTime(2026, 11, 15, 10, 0); // 10:00 AM (inside)
      final delay = RoutineSchedulerService.calculateNextTriggerDelaySeconds(schedule, now);

      expect(delay, 20 * 60); // 1200 seconds
    });

    test('calculateNextTriggerDelaySeconds calculates time until active window start when outside', () {
      const schedule = RoutineSchedule(
        type: ScheduleType.interval,
        intervalMinutes: 20,
        activeHourStart: 9,
        activeHourEnd: 18,
      );

      final now = DateTime(2026, 11, 15, 7, 0); // 7:00 AM (2 hours before 9:00 AM)
      final delay = RoutineSchedulerService.calculateNextTriggerDelaySeconds(schedule, now);

      expect(delay, 2 * 3600); // 7200 seconds
    });

    test('calculateNextTriggerDelaySeconds calculates daily specific time', () {
      const schedule = RoutineSchedule(
        type: ScheduleType.dailyTime,
        dailyHour: 15,
        dailyMinute: 30,
      );

      final now = DateTime(2026, 11, 15, 14, 30); // 1 hour before 15:30
      final delay = RoutineSchedulerService.calculateNextTriggerDelaySeconds(schedule, now);

      expect(delay, 3600);
    });
  });

  group('RoutineLedgerEntry & Anti-looping Hashing', () {
    test('computeHash produces identical deterministic hashes ignoring case/whitespace', () {
      final hash1 = RoutineLedgerEntry.computeHash('Alice', 'Hello, are you available?');
      final hash2 = RoutineLedgerEntry.computeHash(' alice ', '  hello, are you available?  ');
      final hashDifferent = RoutineLedgerEntry.computeHash('Bob', 'Hello, are you available?');

      expect(hash1, hash2);
      expect(hash1, isNot(hashDifferent));
    });

    test('Serializes and deserializes RoutineLedgerEntry', () {
      final entry = RoutineLedgerEntry(
        id: 'entry_1',
        routineId: 'whatsapp_auto_responder',
        timestamp: DateTime(2026, 11, 15, 10, 30),
        targetAppPackage: 'com.whatsapp',
        senderIdentifier: 'Alice Smith',
        messageSnippet: 'Meeting at 3 PM?',
        agentReply: 'Yes, that works perfectly for me!',
        status: 'sent',
      );

      final jsonMap = entry.toJson();
      final roundtrip = RoutineLedgerEntry.fromJson(jsonMap);

      expect(roundtrip.id, 'entry_1');
      expect(roundtrip.routineId, 'whatsapp_auto_responder');
      expect(roundtrip.targetAppPackage, 'com.whatsapp');
      expect(roundtrip.senderIdentifier, 'Alice Smith');
      expect(roundtrip.messageSnippet, 'Meeting at 3 PM?');
      expect(roundtrip.agentReply, 'Yes, that works perfectly for me!');
      expect(roundtrip.status, 'sent');
      expect(roundtrip.messageSnippetHash, entry.messageSnippetHash);
    });
  });

  group('Task Execution History Trace & Observability', () {
    test('Structured trace items serialize and preserve reasoning, action, params, and result', () {
      final trace = [
        {
          'info': 'Starting routine "WhatsApp Check"',
          'timestamp': '2026-11-15T12:00:00.000Z',
        },
        {
          'step': 1,
          'action': 'open_app',
          'params': {'app_name': 'WhatsApp'},
          'reasoning': 'Opening WhatsApp to check for incoming messages',
          'result': 'Open app "WhatsApp" succeeded',
          'status': 'success',
          'timestamp': '2026-11-15T12:00:03.000Z',
        },
        {
          'step': 2,
          'action': 'click_text',
          'params': {'text': 'Alice'},
          'reasoning': 'Tapping chat with Alice to read unread message',
          'result': 'Click "Alice" succeeded',
          'status': 'success',
          'timestamp': '2026-11-15T12:00:05.000Z',
        },
      ];

      final encoded = jsonEncode(trace);
      final decoded = jsonDecode(encoded) as List<dynamic>;

      expect(decoded.length, 3);
      final step2 = decoded[2] as Map<String, dynamic>;
      expect(step2['step'], 2);
      expect(step2['action'], 'click_text');
      expect(step2['reasoning'], 'Tapping chat with Alice to read unread message');
      expect(step2['status'], 'success');
    });
  });

  group('HITL Notify Level, Settings & Neutral hitl_timeout', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      HitlSettingsService().configureForTest();
    });

    test('RoutineTelegramNotifyLevel.hitlOnly allows HITL but suppresses automated telemetry', () {
      expect(
        RoutineTelegramNotifyLevel.fromName('hitlOnly'),
        RoutineTelegramNotifyLevel.hitlOnly,
      );
      expect(
        RoutineTelegramNotifyLevel.fromName('hitl_only'),
        RoutineTelegramNotifyLevel.hitlOnly,
      );

      expect(RoutineTelegramNotifyLevel.off.allowsHitl, isFalse);
      expect(RoutineTelegramNotifyLevel.hitlOnly.allowsHitl, isTrue);
      expect(RoutineTelegramNotifyLevel.basic.allowsHitl, isTrue);
      expect(RoutineTelegramNotifyLevel.important.allowsHitl, isTrue);
      expect(RoutineTelegramNotifyLevel.detailed.allowsHitl, isTrue);

      expect(RoutineTelegramNotifyLevel.off.sendsStatusSummary, isFalse);
      expect(RoutineTelegramNotifyLevel.hitlOnly.sendsStatusSummary, isFalse);
      expect(RoutineTelegramNotifyLevel.basic.sendsStatusSummary, isTrue);
      expect(RoutineTelegramNotifyLevel.important.sendsStatusSummary, isTrue);
      expect(RoutineTelegramNotifyLevel.detailed.sendsStatusSummary, isTrue);
    });

    test('HitlSettingsService clamps timeout to 5..300m and persists screenshot toggle', () async {
      await HitlSettingsService().saveSettings(
        timeoutMinutes: 1,
        allowScreenshots: false,
      );
      expect(HitlSettingsService().timeoutMinutes, 5);
      expect(HitlSettingsService().allowScreenshots, isFalse);

      await HitlSettingsService().saveSettings(timeoutMinutes: 999);
      expect(HitlSettingsService().timeoutMinutes, 300);

      await HitlSettingsService().init(forceReload: true);
      expect(HitlSettingsService().timeoutMinutes, 300);
      expect(HitlSettingsService().allowScreenshots, isFalse);
    });

    test('RoutineService.recordRunResult treats hitl_timeout neutrally without incrementing consecutiveFailures', () async {
      await RoutineService().init();
      final r = AutonomousRoutine(
        id: 'hitl_neutral_test',
        name: 'HITL Neutral Test',
        description: 'Test',
        personaId: 'general_assistant',
        goalPrompt: 'Goal',
        successCriteria: 'Criteria',
        guardrails: const RoutineGuardrails(pauseOnConsecutiveFailures: 3),
        isEnabled: true,
      );
      await RoutineService().saveRoutine(r);

      await RoutineService().recordRunResult(
        r.id,
        status: 'failed',
        failureReason: 'err1',
      );
      await RoutineService().recordRunResult(
        r.id,
        status: 'failed',
        failureReason: 'err2',
      );
      var updated = RoutineService().getRoutineById(r.id)!;
      expect(updated.consecutiveFailures, 2);
      expect(updated.isEnabled, isTrue);

      await RoutineService().recordRunResult(
        r.id,
        status: 'hitl_timeout',
        failureReason: 'No user reply in time',
      );
      updated = RoutineService().getRoutineById(r.id)!;
      expect(updated.consecutiveFailures, 2);
      expect(updated.isEnabled, isTrue);
      expect(updated.lastRunStatus, 'hitl_timeout');
    });
  });

  group('RoutineService Global Sequence & Priority (#30)', () {
    AutonomousRoutine makeRoutine(String id, String name, {bool enabled = true}) =>
        AutonomousRoutine(
          id: id,
          name: name,
          description: 'Test $name',
          personaId: 'general_assistant',
          goalPrompt: 'Goal $name',
          successCriteria: 'Done',
          isEnabled: enabled,
        );

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => Duration.zero,
      );
    });

    test('reorderRoutines persists sequence across reloads and retains paused rank', () async {
      final dir = await Directory.systemTemp.createTemp('routine_order_test_');
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      RoutineService().configureForTest(
        initialRoutines: [
          makeRoutine('r1', 'First'),
          makeRoutine('r2', 'Second (Paused)', enabled: false),
          makeRoutine('r3', 'Third'),
        ],
        directoryProvider: () async => dir,
        skipDiskIo: false,
      );

      expect(RoutineService().getPriorityRank('r1'), 0);
      expect(RoutineService().getPriorityRank('r2'), 1);
      expect(RoutineService().getPriorityRank('r3'), 2);
      expect(RoutineService().getPriorityRank('missing'), isNull);

      await RoutineService().reorderRoutines(['r3', 'r2', 'r1']);

      expect(
        RoutineService().getAllRoutines().map((r) => r.id).toList(),
        ['r3', 'r2', 'r1'],
      );
      expect(RoutineService().getPriorityRank('r3'), 0);
      expect(RoutineService().getPriorityRank('r2'), 1);
      expect(RoutineService().getPriorityRank('r1'), 2);

      // Reload from disk in fresh state
      RoutineService().configureForTest(
        directoryProvider: () async => dir,
        skipDiskIo: false,
        isLoaded: false,
      );
      await RoutineService().init();
      expect(
        RoutineService().getAllRoutines().map((r) => r.id).toList(),
        ['r3', 'r2', 'r1'],
      );

      // Toggling pause/enable preserves slot
      await RoutineService().toggleRoutine('r2', true);
      expect(RoutineService().getPriorityRank('r2'), 1);

      // New save appends at #N+1; deleting compacts remaining ranks
      await RoutineService().saveRoutine(makeRoutine('r4', 'Fourth'));
      expect(RoutineService().getPriorityRank('r4'), 3);
      await RoutineService().deleteRoutine('r2');
      expect(
        RoutineService().getAllRoutines().map((r) => r.id).toList(),
        ['r3', 'r1', 'r4'],
      );
      expect(RoutineService().getPriorityRank('r1'), 1);
      expect(RoutineService().getPriorityRank('r4'), 2);
    });

    test('reorderRoutines reconciles concurrent additions and ignores deleted IDs', () async {
      RoutineService().configureForTest(
        initialRoutines: [
          makeRoutine('a', 'A'),
          makeRoutine('b', 'B'),
          makeRoutine('c', 'C (new)'),
        ],
        skipDiskIo: true,
      );

      await RoutineService().reorderRoutines(['b', 'deleted_id', 'a']);
      expect(
        RoutineService().getAllRoutines().map((r) => r.id).toList(),
        ['b', 'a', 'c'],
      );
    });

    test('applyImportedRoutines preserves local rank on overwrite and appends net-new in bundle order', () async {
      RoutineService().configureForTest(
        initialRoutines: [
          makeRoutine('r1', 'Local One'),
          makeRoutine('r2', 'Local Two'),
          makeRoutine('r3', 'Local Three'),
        ],
        skipDiskIo: true,
      );

      await RoutineService().applyImportedRoutines([
        makeRoutine('r2', 'Updated Two'),
        makeRoutine('r4', 'Imported Four'),
        makeRoutine('r5', 'Imported Five'),
      ]);

      expect(
        RoutineService().getAllRoutines().map((r) => r.id).toList(),
        ['r1', 'r2', 'r3', 'r4', 'r5'],
      );
      expect(RoutineService().getRoutineById('r2')?.name, 'Updated Two');
    });
  });
}
