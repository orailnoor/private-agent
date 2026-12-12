import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/autonomous_routine.dart';
import 'package:private_agent/models/routine_trigger.dart';
import 'package:private_agent/models/transfer_bundle.dart';
import 'package:private_agent/screens/routine_editor_screen.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_ledger_service.dart';
import 'package:private_agent/services/routine_scheduler_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/shizuku_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/services/task_history_logger.dart';
import 'package:private_agent/services/task_queue_service.dart';
import 'package:private_agent/services/transfer_bundle_service.dart';
import 'package:private_agent/services/trigger_registry.dart';

class _TriggerStubAiService extends AiService {
  final List<String> capturedPrompts = [];
  final String Function(String systemPrompt, String prompt) responder;

  _TriggerStubAiService(this.responder);

  @override
  bool get isConfigured => true;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    capturedPrompts.add(prompt);
    return AiResponse(responder(systemPrompt, prompt), 50);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const accessibilityChannel = MethodChannel('com.privateagent/accessibility');
  const notificationsChannel = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;
  late bool mockUserInteracting;
  late List<Map<String, dynamic>> scheduledAlarms;
  late List<Map<String, dynamic>> syncedIndexes;
  late List<Map<String, dynamic>> pendingRoutineTriggersResponse;
  late List<Map<String, dynamic>> pendingTriggerEventsResponse;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('routine_triggers_test_');
    mockUserInteracting = false;
    scheduledAlarms = [];
    syncedIndexes = [];
    pendingRoutineTriggersResponse = [];
    pendingTriggerEventsResponse = [];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (MethodCall call) async {
      return tempDir.path;
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationsChannel, (MethodCall call) async {
      return true;
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
      switch (call.method) {
        case 'isServiceRunning':
        case 'isScreenInteractive':
        case 'setKeepScreenOn':
        case 'setTaskKeepAwake':
        case 'setShowWhenLocked':
        case 'startRoutineForegroundService':
        case 'stopRoutineForegroundService':
        case 'startBackgroundService':
        case 'updateStopOverlay':
        case 'pressHome':
        case 'lockScreen':
        case 'wakeScreen':
        case 'dismissKeyguard':
        case 'typeText':
        case 'canScheduleExactAlarms':
        case 'cancelRoutineAlarm':
          return true;
        case 'isNotificationAccessEnabled':
        case 'isKeyguardLocked':
          return false;
        case 'isUserInteracting':
          return mockUserInteracting;
        case 'checkNativePermissions':
          return <String, bool>{
            'android.permission.RECEIVE_SMS': false,
            'android.permission.READ_PHONE_STATE': true,
            'android.permission.READ_CALL_LOG': false,
            'android.permission.READ_CONTACTS': true,
          };
        case 'scheduleRoutineAlarm':
          scheduledAlarms.add(Map<String, dynamic>.from(call.arguments as Map));
          return true;
        case 'syncTriggerIndex':
          final idx = (call.arguments as Map)['index'] as Map;
          syncedIndexes.add(Map<String, dynamic>.from(idx));
          return true;
        case 'consumePendingStop':
          return {'requested': false, 'clearQueue': false};
        case 'getPendingRoutineTriggers':
          final copy = List<Map<String, dynamic>>.from(
            pendingRoutineTriggersResponse,
          );
          pendingRoutineTriggersResponse.clear();
          return copy;
        case 'getPendingTriggerEvents':
          final copy = List<Map<String, dynamic>>.from(
            pendingTriggerEventsResponse,
          );
          pendingTriggerEventsResponse.clear();
          return copy;
        case 'getPendingRoutines':
          return <String>[];
        case 'getCurrentPackage':
          return 'com.whatsapp';
        case 'dumpScreen':
          return [
            {
              'text': 'Reply box',
              'contentDescription': '',
              'className': 'android.widget.EditText',
              'isClickable': true,
              'isEditable': true,
              'isScrollable': false,
              'bounds': {'left': 10, 'top': 800, 'right': 900, 'bottom': 900},
              'index': 0,
              'depth': 1,
            },
          ];
        default:
          return null;
      }
    });

    CustomSkillService().configureForTest(
      initialSkills: const [],
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    PersonaService().configureForTest(
      initialPersonas: [
        AgentPersona(
          id: 'general_assistant',
          name: 'General Assistant',
          description: 'Default everyday assistant',
          isDefault: true,
        ),
      ],
      activePersonaId: 'general_assistant',
      isAutoPersonaMode: true,
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    RoutineService().configureForTest(
      initialRoutines: const [],
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    PersonaMemoryService().configureForTest(
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    TaskQueueService().configureForTest(
      startupDelayGenerator: () => Duration.zero,
    );
    RoutineSchedulerService().resetTriggerStateForTest();
    await RoutineLedgerService().clearLedger();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('RoutineTrigger Model & Legacy Migration', () {
    test('serializes multi-trigger AutonomousRoutine and activeUserPolicy roundtrip', () {
      const routine = AutonomousRoutine(
        id: 'multi_1',
        name: 'Multi-Trigger Responder',
        description: 'Handles WhatsApp notifications or periodic fallback',
        personaId: 'general_assistant',
        goalPrompt: 'Reply to {{trigger.title}}: {{trigger.text}}',
        successCriteria: 'Done',
        executionMode: RoutineExecutionMode.supervised,
        activeUserPolicy: RoutineActiveUserPolicy.skip,
        triggers: [
          RoutineTrigger(
            id: 't_notif',
            type: BuiltinTriggerTypes.newNotification,
            cooldownSeconds: 45,
            queuePolicy: TriggerQueuePolicy.replacePending,
            activeHourStart: 22,
            activeHourEnd: 6,
            config: {
              'package_names': ['com.whatsapp'],
              'title_filter': 'Alice',
              'ignore_ongoing': true,
              'ignore_group_summary': true,
            },
          ),
          RoutineTrigger(
            id: 't_timer',
            type: BuiltinTriggerTypes.timeInterval,
            cooldownSeconds: 0,
            queuePolicy: TriggerQueuePolicy.allowStack,
            config: {'interval_minutes': 60},
          ),
        ],
      );

      final roundtrip = AutonomousRoutine.fromJson(routine.toJson());
      expect(roundtrip.activeUserPolicy, RoutineActiveUserPolicy.skip);
      expect(roundtrip.effectiveTriggers.length, 2);
      expect(roundtrip.effectiveTriggers[0].type, BuiltinTriggerTypes.newNotification);
      expect(roundtrip.effectiveTriggers[0].cooldownSeconds, 45);
      expect(
        roundtrip.effectiveTriggers[0].queuePolicy,
        TriggerQueuePolicy.replacePending,
      );
      expect(
        roundtrip.effectiveTriggers[0].isWithinActiveWindow(DateTime(2026, 12, 1, 23, 30)),
        isTrue,
      );
      expect(
        roundtrip.effectiveTriggers[0].isWithinActiveWindow(DateTime(2026, 12, 1, 14, 0)),
        isFalse,
      );
      expect(roundtrip.schedule.intervalMinutes, 60);
    });

    test('transparently migrates legacy schedule JSON when triggers field is absent', () {
      final legacyJson = {
        'id': 'legacy_daily_1',
        'name': 'Daily Brief',
        'description': 'Legacy daily routine',
        'persona_id': 'general_assistant',
        'goal_prompt': 'Summarize inbox',
        'success_criteria': 'Summary done',
        'execution_mode': 'autonomous',
        'schedule': {
          'type': 'dailyTime',
          'interval_minutes': 30,
          'daily_hour': 8,
          'daily_minute': 15,
          'active_hour_start': 7,
          'active_hour_end': 22,
          'is_enabled': true,
        },
      };

      final migrated = AutonomousRoutine.fromJson(legacyJson);
      expect(migrated.effectiveTriggers.length, 1);
      final t = migrated.effectiveTriggers.first;
      expect(t.type, BuiltinTriggerTypes.timeDaily);
      expect(t.config['daily_hour'], 8);
      expect(t.config['daily_minute'], 15);
      expect(migrated.schedule.type, ScheduleType.dailyTime);
      expect(migrated.schedule.dailyHour, 8);
      expect(migrated.schedule.dailyMinute, 15);
    });
  });

  group('TriggerRegistry Schemas, Matching, Extensibility & Templating', () {
    test('new_notification matches package, text/title, regex, and filters ongoing/group summaries', () {
      final reg = TriggerRegistry();
      const trigger = RoutineTrigger(
        id: 'notif_1',
        type: BuiltinTriggerTypes.newNotification,
        config: {
          'package_names': ['com.whatsapp', 'org.telegram.messenger'],
          'title_filter': 'Alice',
          'text_filter': r'urgent|asap',
          'use_regex': true,
          'ignore_ongoing': true,
          'ignore_group_summary': true,
        },
      );

      expect(
        reg.matches(
          trigger,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.newNotification,
            payload: {
              'package': 'com.whatsapp',
              'title': 'Alice Smith',
              'text': 'Please check ASAP',
              'is_ongoing': false,
              'is_group_summary': false,
            },
          ),
        ),
        isTrue,
      );

      // Ongoing filtered out
      expect(
        reg.matches(
          trigger,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.newNotification,
            payload: {
              'package': 'com.whatsapp',
              'title': 'Alice Smith',
              'text': 'Urgent backup running',
              'is_ongoing': true,
            },
          ),
        ),
        isFalse,
      );

      // Group summary filtered out
      expect(
        reg.matches(
          trigger,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.newNotification,
            payload: {
              'package': 'com.whatsapp',
              'title': 'Alice Smith',
              'text': '2 urgent messages',
              'is_group_summary': true,
            },
          ),
        ),
        isFalse,
      );

      // Non-matching package rejected
      expect(
        reg.matches(
          trigger,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.newNotification,
            payload: {
              'package': 'com.google.android.gm',
              'title': 'Alice Smith',
              'text': 'URGENT',
            },
          ),
        ),
        isFalse,
      );

      // Invalid regex fails safely without throwing
      const badRegexTrigger = RoutineTrigger(
        id: 'bad_rx',
        type: BuiltinTriggerTypes.newNotification,
        config: {
          'title_filter': '[unclosed(',
          'use_regex': true,
        },
      );
      expect(
        reg.matches(
          badRegexTrigger,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.newNotification,
            payload: {'package': 'com.whatsapp', 'title': 'Alice'},
          ),
        ),
        isFalse,
      );
    });

    test('incoming_call supports missed_call vs ringing, digit matching, and wildcard fallback', () {
      final reg = TriggerRegistry();
      const missedSpecific = RoutineTrigger(
        id: 'call_missed',
        type: BuiltinTriggerTypes.incomingCall,
        config: {
          'call_event': 'missed_call',
          'caller_filter': '5551234',
        },
      );
      const missedWildcard = RoutineTrigger(
        id: 'call_any',
        type: BuiltinTriggerTypes.incomingCall,
        config: {
          'call_event': 'missed_call',
          'caller_filter': '',
        },
      );

      // Ringing ignored by missed_call trigger
      expect(
        reg.matches(
          missedSpecific,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.incomingCall,
            payload: {'call_event': 'ringing', 'phone_number': '+1 (555) 123-4'},
          ),
        ),
        isFalse,
      );

      // Normalized digit match succeeds
      expect(
        reg.matches(
          missedSpecific,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.incomingCall,
            payload: {
              'call_event': 'missed_call',
              'phone_number': '+1 555-1234',
              'contact_name': 'Work',
            },
          ),
        ),
        isTrue,
      );

      // Wildcard still triggers even if READ_CALL_LOG was denied (empty phone_number)
      expect(
        reg.matches(
          missedWildcard,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.incomingCall,
            payload: {'call_event': 'missed_call', 'phone_number': ''},
          ),
        ),
        isTrue,
      );
    });

    test('new_sms and boot_completed match filters and renderTemplate interpolates safely', () {
      final reg = TriggerRegistry();
      const smsTrigger = RoutineTrigger(
        id: 'sms_1',
        type: BuiltinTriggerTypes.newSms,
        config: {'sender_filter': 'Bank', 'body_filter': 'OTP'},
      );
      final smsEvent = TriggerEvent(
        triggerType: BuiltinTriggerTypes.newSms,
        payload: {
          'sender': '+1555999',
          'contact_name': 'Bank Alerts',
          'body': 'Your OTP is 123456',
        },
      );

      expect(reg.matches(smsTrigger, smsEvent), isTrue);
      expect(
        reg.renderTemplate(
          'Handle {{trigger.contact_name}} ({{trigger.sender}}): {{trigger.body}} [{{trigger.missing_key}}]',
          smsEvent,
        ),
        'Handle Bank Alerts (+1555999): Your OTP is 123456 []',
      );
      final block = reg.buildPromptContextBlock(smsEvent);
      expect(block, contains('TRIGGER EVENT (New SMS)'));
      expect(block, contains('Your OTP is 123456'));

      const bootTrigger = RoutineTrigger(
        id: 'boot_1',
        type: BuiltinTriggerTypes.bootCompleted,
        config: {'delay_seconds': 30},
      );
      expect(
        reg.matches(
          bootTrigger,
          TriggerEvent(
            triggerType: BuiltinTriggerTypes.bootCompleted,
            payload: {'boot_action': 'android.intent.action.BOOT_COMPLETED'},
          ),
        ),
        isTrue,
      );
    });

    test('supports registering custom future trigger descriptors cleanly', () {
      final reg = TriggerRegistry();
      reg.register(TriggerDescriptor(
        typeId: 'battery_low',
        displayName: 'Battery Low',
        description: 'Fires below threshold',
        category: TriggerCategory.system,
        iconKey: 'power',
        matcher: (t, e) => (e.payload['level'] as int? ?? 100) <= (t.config['threshold'] as int? ?? 20),
        summaryFormatter: (t) => 'Battery <= ${t.config['threshold'] ?? 20}%',
      ));
      addTearDown(() => reg.unregister('battery_low'));

      const customTrigger = RoutineTrigger(
        id: 'bat_1',
        type: 'battery_low',
        config: {'threshold': 15},
      );
      expect(
        reg.matches(
          customTrigger,
          TriggerEvent(triggerType: 'battery_low', payload: {'level': 12}),
        ),
        isTrue,
      );
      expect(reg.summarizeTrigger(customTrigger), 'Battery <= 15%');
    });
  });

  group('RoutineSchedulerService Event Routing, Cooldowns, Queue Policies & User Gating', () {
    test('syncAllSchedules builds native trigger index and schedules multi-time triggers', () async {
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_multi',
            name: 'Multi Routine',
            description: 'Notif + 2 daily alarms',
            personaId: 'general_assistant',
            goalPrompt: 'Run check',
            successCriteria: 'Done',
            activeUserPolicy: RoutineActiveUserPolicy.skip,
            triggers: [
              RoutineTrigger(
                id: 't_notif',
                type: BuiltinTriggerTypes.newNotification,
                config: {'package_names': ['com.whatsapp']},
              ),
              RoutineTrigger(
                id: 't_boot',
                type: BuiltinTriggerTypes.bootCompleted,
                config: {'delay_seconds': 45},
              ),
              RoutineTrigger(
                id: 't_morning',
                type: BuiltinTriggerTypes.timeDaily,
                config: {'daily_hour': 8, 'daily_minute': 0},
              ),
              RoutineTrigger(
                id: 't_evening',
                type: BuiltinTriggerTypes.timeDaily,
                config: {'daily_hour': 20, 'daily_minute': 0},
              ),
            ],
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await RoutineSchedulerService().syncAllSchedules();

      expect(scheduledAlarms.length, 2);
      expect(
        scheduledAlarms.map((a) => a['triggerId']).toSet(),
        {'t_morning', 't_evening'},
      );
      expect(syncedIndexes.isNotEmpty, isTrue);
      final idx = syncedIndexes.last;
      expect(
        idx['enabled_event_types'],
        containsAll(['new_notification', 'boot_completed']),
      );
      expect(idx['notification_packages'], ['com.whatsapp']);
      expect(idx['notification_wildcard'], isFalse);
      expect((idx['boot_triggers'] as List).first['delay_seconds'], 45);
      expect(
        (idx['routine_active_user_policies'] as Map)['r_multi'],
        'skip',
      );
    });

    test('enforces per-trigger cooldownSeconds and OR matching across triggers', () async {
      var now = DateTime(2026, 12, 1, 10, 0, 0);
      RoutineSchedulerService().resetTriggerStateForTest(clock: () => now);

      final executedPayloads = <Map<String, dynamic>?>[];
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_cd',
            name: 'Cooldown Routine',
            description: 'Test cooldown',
            personaId: 'general_assistant',
            goalPrompt: 'Handle {{trigger.body}}',
            successCriteria: 'Done',
            triggers: [
              RoutineTrigger(
                id: 't_sms',
                type: BuiltinTriggerTypes.newSms,
                cooldownSeconds: 60,
                queuePolicy: TriggerQueuePolicy.allowStack,
                config: {'sender_filter': 'Alice'},
              ),
            ],
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          routine, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          executedPayloads.add(triggerPayload);
          return 'Done.';
        },
      );

      final hit1 = await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'evt_1',
          triggerType: BuiltinTriggerTypes.newSms,
          payload: {'sender': 'Alice', 'body': 'First'},
        ),
      );
      expect(hit1, ['r_cd']);

      // Within 60s cooldown -> suppressed
      now = now.add(const Duration(seconds: 20));
      final hit2 = await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'evt_2',
          triggerType: BuiltinTriggerTypes.newSms,
          payload: {'sender': 'Alice', 'body': 'Second'},
        ),
      );
      expect(hit2, isEmpty);

      // After 60s -> fires again
      now = now.add(const Duration(seconds: 45));
      final hit3 = await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'evt_3',
          triggerType: BuiltinTriggerTypes.newSms,
          payload: {'sender': 'Alice', 'body': 'Third'},
        ),
      );
      expect(hit3, ['r_cd']);

      await Future.delayed(const Duration(milliseconds: 50));
      expect(executedPayloads.length, 2);
      expect(executedPayloads[0]?['body'], 'First');
      expect(executedPayloads[1]?['body'], 'Third');
    });

    test('enforces replacePending and skipIfQueuedOrRunning queue policies', () async {
      final gate1 = Completer<void>();
      final started1 = Completer<void>();
      final ranBodies = <String>[];

      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_replace',
            name: 'Replace Pending Routine',
            description: 'Keeps latest queued event',
            personaId: 'general_assistant',
            goalPrompt: 'Handle {{trigger.text}}',
            successCriteria: 'Done',
            triggers: [
              RoutineTrigger(
                id: 't_n',
                type: BuiltinTriggerTypes.newNotification,
                cooldownSeconds: 0,
                queuePolicy: TriggerQueuePolicy.replacePending,
                config: {'package_names': ['com.whatsapp']},
              ),
            ],
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          routine, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          final text = triggerPayload?['text']?.toString() ?? '';
          ranBodies.add(text);
          if (text == 'msg1') {
            started1.complete();
            await gate1.future;
          }
          return 'Done.';
        },
      );

      await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'e1',
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'text': 'msg1'},
        ),
      );
      await started1.future;

      await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'e2',
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'text': 'msg2'},
        ),
      );
      await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'e3',
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'text': 'msg3'},
        ),
      );

      expect(TaskQueueService().queuedCount, 1);
      expect(TaskQueueService().queuedTasks.first.triggerPayload?['text'], 'msg3');

      gate1.complete();
      await Future.delayed(const Duration(milliseconds: 50));
      expect(ranBodies, ['msg1', 'msg3']);
    });

    test('enforces skipIfQueuedOrRunning queue policy and drains pending native trigger queues', () async {
      final gate = Completer<void>();
      final started = Completer<void>();
      final ranTexts = <String>[];

      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_skip_busy',
            name: 'Skip When Busy',
            description: 'Drops overlapping events while active',
            personaId: 'general_assistant',
            goalPrompt: 'Handle {{trigger.text}}',
            successCriteria: 'Done',
            triggers: [
              RoutineTrigger(
                id: 't_busy',
                type: BuiltinTriggerTypes.newNotification,
                cooldownSeconds: 0,
                queuePolicy: TriggerQueuePolicy.skipIfQueuedOrRunning,
                config: {'package_names': ['com.whatsapp']},
              ),
            ],
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          routine, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          final txt = triggerPayload?['text']?.toString() ?? '';
          ranTexts.add(txt);
          if (txt == 'first' && !started.isCompleted) {
            started.complete();
            await gate.future;
          }
          return 'Done.';
        },
      );

      pendingTriggerEventsResponse.add({
        'event_id': 'native_evt_1',
        'trigger_type': BuiltinTriggerTypes.newNotification,
        'received_at': DateTime(2026, 12, 1, 10).toIso8601String(),
        'payload': {'package': 'com.whatsapp', 'text': 'first'},
      });

      await RoutineSchedulerService().drainPendingRoutines();
      await started.future;

      final secondHit = await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'native_evt_2',
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'text': 'second'},
        ),
      );
      expect(secondHit, isEmpty);
      expect(TaskQueueService().queuedCount, 0);

      gate.complete();
      await Future.delayed(const Duration(milliseconds: 50));
      expect(ranTexts, ['first']);
    });

    test('activeUserPolicy postpone5m preserves trigger payload & neutral statuses do not increment consecutiveFailures', () async {
      mockUserInteracting = true;
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_postpone',
            name: 'Postpone Routine',
            description: 'Preserves payload when postponed',
            personaId: 'general_assistant',
            goalPrompt: 'Handle {{trigger.body}}',
            successCriteria: 'Done',
            activeUserPolicy: RoutineActiveUserPolicy.postpone5m,
            guardrails: RoutineGuardrails(pauseOnConsecutiveFailures: 2),
          ),
          AutonomousRoutine(
            id: 'r_skip',
            name: 'Skip Routine',
            description: 'Skips when user active',
            personaId: 'general_assistant',
            goalPrompt: 'Check',
            successCriteria: 'Done',
            activeUserPolicy: RoutineActiveUserPolicy.skip,
            guardrails: RoutineGuardrails(pauseOnConsecutiveFailures: 2),
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          routine, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          return 'Should not execute while user active';
        },
      );

      final res1 = await RoutineSchedulerService().triggerRoutine(
        'r_postpone',
        triggerType: BuiltinTriggerTypes.newSms,
        triggerPayload: {'sender': 'Mom', 'body': 'Call back'},
      );
      expect(res1, 'Postponed');

      final postponeAlarm = scheduledAlarms.last;
      expect(postponeAlarm['routineId'], 'r_postpone');
      expect(postponeAlarm['delaySeconds'], 300);
      expect(postponeAlarm['triggerType'], BuiltinTriggerTypes.newSms);
      final decodedPayload =
          jsonDecode(postponeAlarm['triggerPayloadJson'] as String) as Map;
      expect(decodedPayload['sender'], 'Mom');

      final postponedState = RoutineService().getRoutineById('r_postpone')!;
      expect(postponedState.consecutiveFailures, 0);
      expect(postponedState.isEnabled, isTrue);

      final res2 = await RoutineSchedulerService().triggerRoutine(
        'r_skip',
        triggerType: BuiltinTriggerTypes.newNotification,
        triggerPayload: {'package': 'com.whatsapp', 'text': 'Hi'},
      );
      expect(res2, 'Skipped (user active)');
      final skippedState = RoutineService().getRoutineById('r_skip')!;
      expect(skippedState.consecutiveFailures, 0);
      expect(skippedState.isEnabled, isTrue);
    });

    test('heals stale consecutiveFailures on disk load and keeps routine active after manual runs, cancellations, and LLM prose mentioning failed', () async {
      // Simulate autonomous_routines.json already on disk with enabled routine + stale failure count >= threshold
      final routinesFile = File('${tempDir.path}/autonomous_routines.json');
      await routinesFile.writeAsString(jsonEncode([
        const AutonomousRoutine(
          id: 'r_persist',
          name: 'WhatsApp Check',
          description: 'Must stay enabled after completion and manual tests',
          personaId: 'general_assistant',
          goalPrompt: 'Check WhatsApp unread chats',
          successCriteria: 'Done',
          isEnabled: true,
          consecutiveFailures: 3,
          lastRunStatus: 'failed',
          lastFailureReason: 'Previous run error',
          triggers: [
            RoutineTrigger(
              id: 't_interval',
              type: BuiltinTriggerTypes.timeInterval,
              config: {'interval_minutes': 30},
            ),
          ],
          guardrails: RoutineGuardrails(pauseOnConsecutiveFailures: 3),
        ).toJson(),
      ]));

      RoutineService().configureForTest(
        directoryProvider: () async => tempDir,
        skipDiskIo: false,
        isLoaded: false,
      );
      await RoutineService().init();

      // 1. Stale counter on an active routine must be healed automatically
      var current = RoutineService().getRoutineById('r_persist')!;
      expect(current.isEnabled, isTrue);
      expect(current.consecutiveFailures, 0);
      expect(current.lastFailureReason, isNull);

      int callNum = 0;
      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          routine, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          callNum++;
          if (callNum == 1) {
            // Normal completion whose LLM summary contains words like "failed" and "cancelled"
            return 'Checked WhatsApp; zero failed chats and 1 meeting cancelled notice found.';
          }
          if (callNum == 2) {
            return 'Routine cancelled.';
          }
          return 'Failed: Accessibility test error';
        },
      );

      // 2. Triggered completion mentioning "failed"/"cancelled" stays enabled and counts as success
      await RoutineSchedulerService().triggerRoutine(
        'r_persist',
        isManual: false,
        triggerType: BuiltinTriggerTypes.timeInterval,
      );
      current = RoutineService().getRoutineById('r_persist')!;
      expect(current.isEnabled, isTrue);
      expect(current.lastRunStatus, 'success');
      expect(current.consecutiveFailures, 0);

      // 3. Triggered run stopped/cancelled stays enabled and does not increment failures
      await RoutineSchedulerService().triggerRoutine(
        'r_persist',
        isManual: false,
        triggerType: BuiltinTriggerTypes.timeInterval,
      );
      current = RoutineService().getRoutineById('r_persist')!;
      expect(current.isEnabled, isTrue);
      expect(current.lastRunStatus, 'cancelled');
      expect(current.consecutiveFailures, 0);

      // 4. Manual executions that fail repeatedly never auto-disable the routine
      for (int i = 0; i < 4; i++) {
        await RoutineSchedulerService().triggerRoutine(
          'r_persist',
          isManual: true,
        );
      }
      current = RoutineService().getRoutineById('r_persist')!;
      expect(current.isEnabled, isTrue);
      expect(current.lastRunStatus, 'failed');
      expect(current.consecutiveFailures, 0);
      // Native trigger index must still keep time/active triggers registered
      expect(syncedIndexes.last['has_active_triggers'], isTrue);
    });
  });

  group('TaskExecutor Trigger Context Injection & Ledger Audit', () {
    test('injects TRIGGER EVENT block, interpolates {{trigger.*}}, and logs real sender in RoutineLedgerService', () async {
      final stubAi = _TriggerStubAiService((sys, prompt) {
        if (sys.contains('evaluation auditor')) {
          return jsonEncode({'criteria_met': true, 'reasoning': 'Reply sent'});
        }
        if (prompt.contains('Step 1/')) {
          return jsonEncode({
            'action': 'type_text',
            'params': {'text': 'Got it, calling shortly!'},
            'reasoning': 'Replying to incoming SMS',
          });
        }
        return jsonEncode({
          'action': 'done',
          'is_complete': true,
          'reasoning': 'Finished',
        });
      });

      final executor = TaskExecutor(
        aiService: stubAi,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      const routine = AutonomousRoutine(
        id: 'sms_exec_1',
        name: 'SMS Auto Reply',
        description: 'Replies to urgent SMS',
        personaId: 'general_assistant',
        goalPrompt:
            'Reply to {{trigger.contact_name}} ({{trigger.sender}}) who wrote "{{trigger.body}}".',
        successCriteria: 'Replied to {{trigger.contact_name}}.',
      );

      final result = await executor.executeAutonomousRoutine(
        routine,
        triggerType: BuiltinTriggerTypes.newSms,
        triggerPayload: {
          'sender': '+15550199',
          'contact_name': 'Mom',
          'body': 'Call me at 5pm',
        },
      );

      expect(result, 'Done.');
      expect(executor.lastRoutineOutcomeStatus, 'success');
      expect(stubAi.capturedPrompts.isNotEmpty, isTrue);
      final firstPrompt = stubAi.capturedPrompts.first;
      expect(firstPrompt, contains('Reply to Mom (+15550199) who wrote "Call me at 5pm".'));
      expect(firstPrompt, contains('TRIGGER EVENT (New SMS):'));
      expect(firstPrompt, contains('Replied to Mom.'));

      await Future.delayed(const Duration(milliseconds: 30));
      final ledger = RoutineLedgerService().getRecentEntries(routineId: 'sms_exec_1');
      expect(ledger.length, 1);
      expect(ledger.first.senderIdentifier, 'Mom');
      expect(ledger.first.messageSnippet, 'Call me at 5pm');
      expect(ledger.first.targetAppPackage, 'sms');

      final history = await TaskHistoryLogger.readHistory();
      expect(history.isNotEmpty, isTrue);
      expect(history.first['goal'], contains('Reply to Mom (+15550199)'));
    });
  });

  group('TransferBundle & RoutineEditorScreen UI Integration', () {
    test('TransferBundle preserves multi-trigger routines and surfaces trigger diffs', () async {
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_export',
            name: 'Notification Handler',
            description: 'Old',
            personaId: 'general_assistant',
            goalPrompt: 'Check app',
            successCriteria: 'Done',
            triggers: [
              RoutineTrigger(
                id: 't1',
                type: BuiltinTriggerTypes.timeInterval,
                config: {'interval_minutes': 30},
              ),
            ],
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      final bundle = TransferBundle(
        routines: const [
          AutonomousRoutine(
            id: 'r_export',
            name: 'Notification Handler',
            description: 'New',
            personaId: 'general_assistant',
            goalPrompt: 'Check {{trigger.package}}',
            successCriteria: 'Done',
            activeUserPolicy: RoutineActiveUserPolicy.skip,
            triggers: [
              RoutineTrigger(
                id: 't2',
                type: BuiltinTriggerTypes.newNotification,
                config: {'package_names': ['com.whatsapp']},
              ),
            ],
          ),
        ],
      );

      final roundtripBundle = TransferBundle.fromJson(
        jsonDecode(bundle.toPrettyJson()) as Map<String, dynamic>,
      );
      expect(
        roundtripBundle.routines.first.effectiveTriggers.first.type,
        BuiltinTriggerTypes.newNotification,
      );

      final plan = TransferBundleService().analyzeBundleJson(bundle.toPrettyJson());
      expect(plan.routineReviews.length, 1);
      final diffs = plan.routineReviews.first.diffLines.join('\n');
      expect(diffs, contains('Triggers:'));
      expect(diffs, contains('Requires: Notification Access'));
    });

    testWidgets('RoutineEditorScreen renders triggers, adds New SMS trigger, and runs Dry-Run Simulator', (tester) async {
      const existing = AutonomousRoutine(
        id: 'edit_1',
        name: 'WhatsApp Notifier',
        description: 'Handles WhatsApp alerts',
        personaId: 'general_assistant',
        goalPrompt: 'Reply to {{trigger.sender}}: {{trigger.body}}',
        successCriteria: 'Replied',
        triggers: [
          RoutineTrigger(
            id: 't_wa',
            type: BuiltinTriggerTypes.newNotification,
            config: {'package_names': ['com.whatsapp']},
          ),
        ],
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: RoutineEditorScreen(routineToEdit: existing),
        ),
      );
      await tester.pumpAndSettle();

      final formScrollable = find
          .descendant(
            of: find.byType(Form),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('Triggers (OR Match)'),
        150.0,
        scrollable: formScrollable,
      );
      expect(find.text('Triggers (OR Match)'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Notification Access: Grant'),
        120.0,
        scrollable: formScrollable,
      );
      expect(find.text('New Notification'), findsOneWidget);
      expect(find.text('Notification Access: Grant'), findsOneWidget);

      // Add a New SMS trigger via Add Trigger sheet
      await tester.scrollUntilVisible(
        find.text('Add Trigger'),
        -120.0,
        scrollable: formScrollable,
      );
      await tester.tap(find.text('Add Trigger'));
      await tester.pumpAndSettle();

      expect(find.text('Add Routine Trigger'), findsOneWidget);
      final sheetScrollable = find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('New SMS'),
        120.0,
        scrollable: sheetScrollable,
      );
      await tester.tap(find.text('New SMS'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Receive SMS: Grant'),
        120.0,
        scrollable: formScrollable,
      );
      expect(find.text('New SMS'), findsWidgets);
      expect(find.text('Receive SMS: Grant'), findsOneWidget);

      // Open Dry-Run Trigger Simulator
      await tester.tap(find.byTooltip('Test / Simulate Trigger'));
      await tester.pumpAndSettle();

      expect(find.text('Trigger Simulator (Dry-Run)'), findsOneWidget);
      final simScrollable = find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('Run Simulation'),
        120.0,
        scrollable: simScrollable,
      );
      await tester.tap(find.text('Run Simulation'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('MATCHED'),
        120.0,
        scrollable: simScrollable,
      );
      expect(find.text('MATCHED'), findsOneWidget);
    });

    testWidgets('RoutineEditorScreen edits guardrails up to 100 steps and 60 minutes', (
      WidgetTester tester,
    ) async {
      const existing = AutonomousRoutine(
        id: 'ui_guardrail_ext',
        name: 'Long Model Routine',
        description: 'Handles slow responses cleanly',
        personaId: 'general_assistant',
        goalPrompt: 'Process inbox thoroughly',
        successCriteria: 'All messages handled',
        guardrails: RoutineGuardrails(
          maxStepsPerRun: 80,
          maxDurationSeconds: 2700,
          pauseOnConsecutiveFailures: 3,
        ),
      );
      RoutineService().configureForTest(
        initialRoutines: const [existing],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.push(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) =>
                            const RoutineEditorScreen(routineToEdit: existing),
                      ),
                    );
                  },
                  child: const Text('Open Editor'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open Editor'));
      await tester.pumpAndSettle();

      final formScrollable = find
          .descendant(
            of: find.byType(Form),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('Policy & Guardrails'),
        150.0,
        scrollable: formScrollable,
      );
      if (find.text('Run Timeout').evaluate().isEmpty) {
        await tester.tap(find.text('Policy & Guardrails'));
        await tester.pumpAndSettle();
      }

      await tester.scrollUntilVisible(
        find.text('45m'),
        120.0,
        scrollable: formScrollable,
      );
      expect(find.text('80'), findsOneWidget);
      expect(find.text('45m'), findsOneWidget);

      // Set timeout to 60 minutes via direct input dialog
      await tester.tap(find.text('45m'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '60',
      );
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.text('60m'), findsOneWidget);

      // Set max steps to 100 via direct input dialog
      await tester.tap(find.text('80'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '100',
      );
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.text('100'), findsOneWidget);

      // Save and verify persisted guardrails (100 steps, 3600 seconds)
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final saved = RoutineService().getRoutineById('ui_guardrail_ext')!;
      expect(saved.guardrails.maxStepsPerRun, 100);
      expect(saved.guardrails.maxDurationSeconds, 3600);
    });

    testWidgets(
      'RoutineEditorScreen selects Telegram notification level and persists choice',
      (WidgetTester tester) async {
        const existing = AutonomousRoutine(
          id: 'ui_tg_notify_level',
          name: 'Notify Level Routine',
          description: 'Verifies Telegram notification granularity chips',
          personaId: 'general_assistant',
          goalPrompt: 'Check unread notifications',
          successCriteria: 'Done',
          telegramNotifyLevel: RoutineTelegramNotifyLevel.important,
        );
        RoutineService().configureForTest(
          initialRoutines: const [existing],
          directoryProvider: () async => tempDir,
          skipDiskIo: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      Navigator.push(
                        ctx,
                        MaterialPageRoute(
                          builder: (_) =>
                              const RoutineEditorScreen(routineToEdit: existing),
                        ),
                      );
                    },
                    child: const Text('Open Editor'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Editor'));
        await tester.pumpAndSettle();

        expect(find.text('Telegram Execution Updates'), findsOneWidget);
        expect(find.text('Off'), findsOneWidget);
        expect(find.text('HITL Only'), findsOneWidget);
        expect(find.text('Basic'), findsOneWidget);
        expect(find.text('Important'), findsOneWidget);
        expect(find.text('Detailed'), findsOneWidget);
        expect(
          find.text(RoutineTelegramNotifyLevel.important.description),
          findsOneWidget,
        );

        await tester.ensureVisible(find.text('HITL Only'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('HITL Only'));
        await tester.pumpAndSettle();
        expect(
          find.text(RoutineTelegramNotifyLevel.hitlOnly.description),
          findsOneWidget,
        );

        await tester.ensureVisible(find.text('Detailed'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Detailed'));
        await tester.pumpAndSettle();
        expect(
          find.text(RoutineTelegramNotifyLevel.detailed.description),
          findsOneWidget,
        );

        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        final saved = RoutineService().getRoutineById('ui_tg_notify_level')!;
        expect(saved.telegramNotifyLevel, RoutineTelegramNotifyLevel.detailed);
      },
    );

    test('handleTriggerEvent and drainPendingRoutines execute multi-matched routines in global sequence order', () async {
      final ranOrder = <String>[];
      const notifTrigger = RoutineTrigger(
        id: 't_wa',
        type: BuiltinTriggerTypes.newNotification,
        cooldownSeconds: 0,
        queuePolicy: TriggerQueuePolicy.allowStack,
        config: {'package_names': ['com.whatsapp']},
      );

      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_first',
            name: 'First Priority',
            description: 'Runs first',
            personaId: 'general_assistant',
            goalPrompt: 'Goal 1',
            successCriteria: 'Done',
            triggers: [notifTrigger],
          ),
          AutonomousRoutine(
            id: 'r_second',
            name: 'Second Priority',
            description: 'Runs second',
            personaId: 'general_assistant',
            goalPrompt: 'Goal 2',
            successCriteria: 'Done',
            triggers: [notifTrigger],
          ),
          AutonomousRoutine(
            id: 'r_third',
            name: 'Third Priority',
            description: 'Runs third',
            personaId: 'general_assistant',
            goalPrompt: 'Goal 3',
            successCriteria: 'Done',
            triggers: [notifTrigger],
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          routine, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          ranOrder.add(routine.id);
          return 'OK';
        },
      );

      // Default order: r_first -> r_second -> r_third
      final matched1 = await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'evt_seq_1',
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'text': 'Hello'},
        ),
      );
      expect(matched1, ['r_first', 'r_second', 'r_third']);
      await Future.delayed(const Duration(milliseconds: 50));
      expect(ranOrder, ['r_first', 'r_second', 'r_third']);

      // Reorder to r_third -> r_first -> r_second and verify trigger dispatch + native drain order
      ranOrder.clear();
      await RoutineService().reorderRoutines(['r_third', 'r_first', 'r_second']);

      final matched2 = await RoutineSchedulerService().handleTriggerEvent(
        TriggerEvent(
          eventId: 'evt_seq_2',
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'text': 'Hello again'},
        ),
      );
      expect(matched2, ['r_third', 'r_first', 'r_second']);
      await Future.delayed(const Duration(milliseconds: 50));
      expect(ranOrder, ['r_third', 'r_first', 'r_second']);

      // Out-of-order native buffered alarms also drain in global sequence order
      ranOrder.clear();
      pendingRoutineTriggersResponse.addAll([
        {'routine_id': 'r_second', 'trigger_type': 'time_daily'},
        {'routine_id': 'r_third', 'trigger_type': 'time_daily'},
        {'routine_id': 'r_first', 'trigger_type': 'time_daily'},
      ]);
      await RoutineSchedulerService().drainPendingRoutines();
      await Future.delayed(const Duration(milliseconds: 50));
      expect(ranOrder, ['r_third', 'r_first', 'r_second']);
    });

    test('TransferBundle exports routines in global sequence order and respects placement rules on import', () async {
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_b',
            name: 'Beta',
            description: 'B',
            personaId: 'general_assistant',
            goalPrompt: 'B',
            successCriteria: 'Done',
          ),
          AutonomousRoutine(
            id: 'r_a',
            name: 'Alpha',
            description: 'A',
            personaId: 'general_assistant',
            goalPrompt: 'A',
            successCriteria: 'Done',
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      final transfer = TransferBundleService();
      final selection = transfer.resolveExportDependencies(
        directSkillIds: const {},
        directPersonaIds: const {},
        directRoutineIds: const {'r_a', 'r_b'},
      );
      final bundle = transfer.buildBundle(selection);
      expect(bundle.routines.map((r) => r.id).toList(), ['r_b', 'r_a']);

      // Simulate device B having [r_local_first, r_a(local second)] and importing bundle [r_b(new), r_a(overwrite)]
      final incomingBundle = TransferBundle(
        routines: const [
          AutonomousRoutine(
            id: 'r_b',
            name: 'Beta Imported',
            description: 'B',
            personaId: 'general_assistant',
            goalPrompt: 'B',
            successCriteria: 'Done',
          ),
          AutonomousRoutine(
            id: 'r_a',
            name: 'Alpha Updated',
            description: 'A2',
            personaId: 'general_assistant',
            goalPrompt: 'A2',
            successCriteria: 'Done',
          ),
        ],
      );
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r_local_first',
            name: 'Local First',
            description: 'Keep #1',
            personaId: 'general_assistant',
            goalPrompt: 'First',
            successCriteria: 'Done',
          ),
          AutonomousRoutine(
            id: 'r_a',
            name: 'Alpha Old',
            description: 'Old',
            personaId: 'general_assistant',
            goalPrompt: 'Old',
            successCriteria: 'Done',
          ),
        ],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      final plan = transfer.analyzeBundleJson(jsonEncode(incomingBundle.toJson()));
      for (final r in plan.routineReviews) {
        if (r.id == 'r_a') {
          r.conflictAction = ImportConflictAction.overwrite;
        }
      }
      await transfer.applyImportPlan(plan, syncRoutineSchedules: false);

      expect(
        RoutineService().getAllRoutines().map((r) => r.id).toList(),
        ['r_local_first', 'r_a', 'r_b'],
      );
      expect(RoutineService().getRoutineById('r_a')?.name, 'Alpha Updated');
    });
  });

  group('Criteria-Triggered Routine Closure & Screen Cleanup', () {
    test('TaskQueueService.isBusyBeyondCurrentTask distinguishes own active slot from queued peers', () async {
      bool? insideSingleTask;
      bool? insideWithQueuedPeer;
      final peerGate = Completer<void>();

      await TaskQueueService().enqueue(
        title: 'Solo Routine',
        source: QueuedTaskSource.externalTrigger,
        execute: () async {
          insideSingleTask = TaskQueueService().isBusyBeyondCurrentTask;
          expect(TaskQueueService().isBusy, isTrue);
          return 'ok';
        },
      );
      expect(insideSingleTask, isFalse);
      expect(TaskQueueService().isBusy, isFalse);

      final firstStarted = Completer<void>();
      final firstGate = Completer<void>();
      final f1 = TaskQueueService().enqueue(
        title: 'First Routine',
        source: QueuedTaskSource.externalTrigger,
        execute: () async {
          if (!firstStarted.isCompleted) firstStarted.complete();
          await firstGate.future;
          insideWithQueuedPeer = TaskQueueService().isBusyBeyondCurrentTask;
          return 'done_1';
        },
      );
      await firstStarted.future;
      final f2 = TaskQueueService().enqueue(
        title: 'Second Routine',
        source: QueuedTaskSource.externalTrigger,
        execute: () async {
          await peerGate.future;
          return 'done_2';
        },
      );

      firstGate.complete();
      await f1;
      expect(insideWithQueuedPeer, isTrue);
      peerGate.complete();
      await f2;
      expect(TaskQueueService().isBusyBeyondCurrentTask, isFalse);
    });

    test('criteria-triggered routine stops execution mode, hides floating Stop button, releases wake locks, and returns to Home screen when unlocked', () async {
      final recordedCalls = <({String method, Map<String, dynamic> args})>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
        final args = call.arguments is Map
            ? Map<String, dynamic>.from(call.arguments as Map)
            : <String, dynamic>{};
        recordedCalls.add((method: call.method, args: args));
        switch (call.method) {
          case 'isServiceRunning':
          case 'isScreenInteractive':
          case 'setKeepScreenOn':
          case 'setTaskKeepAwake':
          case 'setShowWhenLocked':
          case 'startRoutineForegroundService':
          case 'stopRoutineForegroundService':
          case 'releaseWakeLock':
          case 'updateStopOverlay':
          case 'pressHome':
          case 'lockScreen':
          case 'wakeScreen':
          case 'dismissKeyguard':
          case 'canScheduleExactAlarms':
          case 'cancelRoutineAlarm':
            return true;
          case 'isKeyguardLocked':
          case 'isUserInteracting':
            return false;
          case 'syncTriggerIndex':
            return true;
          default:
            return null;
        }
      });

      const routine = AutonomousRoutine(
        id: 'closure_unlocked_routine',
        name: 'SMS Alert Summary',
        description: 'Triggered when SMS arrives',
        personaId: 'general_assistant',
        goalPrompt: 'Summarize SMS from {{trigger.sender}}',
        successCriteria: 'Done',
        isEnabled: true,
        triggers: [
          RoutineTrigger(
            id: 'trig_sms',
            type: BuiltinTriggerTypes.newSms,
            isEnabled: true,
          ),
        ],
      );
      RoutineService().configureForTest(
        initialRoutines: const [routine],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          r, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          RoutineSchedulerService().setCurrentRunOutcome('success');
          return 'Handled SMS trigger cleanly.';
        },
        onGetLastRoutineOutcome: () => 'success',
      );

      final triggeredIds = await RoutineSchedulerService().handleTriggerEvent(
        const TriggerEvent(
          triggerType: BuiltinTriggerTypes.newSms,
          payload: {'sender': 'Bank', 'body': 'Balance update'},
        ),
      );
      expect(triggeredIds, ['closure_unlocked_routine']);

      for (int i = 0; i < 60 && TaskQueueService().isBusy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(TaskQueueService().isBusy, isFalse);

      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'setTaskKeepAwake' &&
              c.args['enabled'] == false &&
              c.args['owner'] == 'routine_scheduler',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'setTaskKeepAwake' &&
              c.args['enabled'] == false &&
              c.args['owner'] == 'routine_executor',
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) => c.method == 'setKeepScreenOn' && c.args['enabled'] == false,
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'stopRoutineForegroundService' &&
              c.args['returnToListener'] == true,
        ),
        isTrue,
      );
      expect(recordedCalls.any((c) => c.method == 'releaseWakeLock'), isTrue);
      expect(
        recordedCalls.any(
          (c) =>
              c.method == 'updateStopOverlay' &&
              c.args['visible'] == false &&
              c.args['queuedCount'] == 0,
        ),
        isTrue,
      );
      expect(recordedCalls.any((c) => c.method == 'pressHome'), isTrue);
      // Display must remain free to time out normally without forced lock when initially unlocked
      expect(recordedCalls.any((c) => c.method == 'lockScreen'), isFalse);
    });

    test('criteria-triggered routine returns Home then re-locks when screen was initially locked, and defers teardown across queued routines', () async {
      final recordedCalls = <({String method, Map<String, dynamic> args})>[];
      var keyguardChecks = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
        final args = call.arguments is Map
            ? Map<String, dynamic>.from(call.arguments as Map)
            : <String, dynamic>{};
        recordedCalls.add((method: call.method, args: args));
        switch (call.method) {
          case 'isKeyguardLocked':
            keyguardChecks++;
            return keyguardChecks == 1; // Locked initially, unlocked by completion
          case 'isUserInteracting':
            return false;
          case 'isServiceRunning':
          case 'isScreenInteractive':
          case 'setKeepScreenOn':
          case 'setTaskKeepAwake':
          case 'setShowWhenLocked':
          case 'startRoutineForegroundService':
          case 'stopRoutineForegroundService':
          case 'releaseWakeLock':
          case 'updateStopOverlay':
          case 'pressHome':
          case 'lockScreen':
          case 'wakeScreen':
          case 'dismissKeyguard':
          case 'canScheduleExactAlarms':
          case 'cancelRoutineAlarm':
          case 'syncTriggerIndex':
            return true;
          default:
            return null;
        }
      });

      const r1 = AutonomousRoutine(
        id: 'closure_r1',
        name: 'First Triggered',
        description: '',
        personaId: 'general_assistant',
        goalPrompt: 'Step 1',
        successCriteria: 'Done',
        isEnabled: true,
        triggers: [
          RoutineTrigger(
            id: 't1',
            type: BuiltinTriggerTypes.newNotification,
            isEnabled: true,
          ),
        ],
      );
      const r2 = AutonomousRoutine(
        id: 'closure_r2',
        name: 'Second Triggered',
        description: '',
        personaId: 'general_assistant',
        goalPrompt: 'Step 2',
        successCriteria: 'Done',
        isEnabled: true,
        triggers: [
          RoutineTrigger(
            id: 't2',
            type: BuiltinTriggerTypes.newNotification,
            isEnabled: true,
          ),
        ],
      );
      RoutineService().configureForTest(
        initialRoutines: const [r1, r2],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      final executedOrder = <String>[];
      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          r, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          executedOrder.add(r.id);
          recordedCalls.add((
            method: 'marker_${r.id}',
            args: {'wasLocked': wasLockedInitially},
          ));
          RoutineSchedulerService().setCurrentRunOutcome('success');
          return 'ok';
        },
        onGetLastRoutineOutcome: () => 'success',
      );

      await RoutineSchedulerService().handleTriggerEvent(
        const TriggerEvent(
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'title': 'Hi', 'text': 'Ping'},
        ),
      );

      for (int i = 0; i < 150 && TaskQueueService().isBusy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(TaskQueueService().isBusy, isFalse);
      expect(executedOrder, ['closure_r1', 'closure_r2']);

      final r2MarkerIdx =
          recordedCalls.indexWhere((c) => c.method == 'marker_closure_r2');
      final stopIdx = recordedCalls.lastIndexWhere(
        (c) => c.method == 'stopRoutineForegroundService',
      );
      final pressHomeIdx =
          recordedCalls.lastIndexWhere((c) => c.method == 'pressHome');
      final lockIdx =
          recordedCalls.lastIndexWhere((c) => c.method == 'lockScreen');

      // Teardown and Home navigation ran only once after the final queued routine completed
      expect(
        recordedCalls
            .where((c) => c.method == 'stopRoutineForegroundService')
            .length,
        1,
      );
      expect(
        recordedCalls.where((c) => c.method == 'pressHome').length,
        1,
      );
      expect(stopIdx, greaterThan(r2MarkerIdx));
      expect(pressHomeIdx, greaterThan(stopIdx));
      expect(lockIdx, greaterThan(pressHomeIdx));
    });

    test('activeUserPolicy skip exits early without pressing Home or touching stopExecutionMode', () async {
      final recordedCalls = <({String method, Map<String, dynamic> args})>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
        final args = call.arguments is Map
            ? Map<String, dynamic>.from(call.arguments as Map)
            : <String, dynamic>{};
        recordedCalls.add((method: call.method, args: args));
        switch (call.method) {
          case 'isUserInteracting':
            return true;
          case 'isServiceRunning':
          case 'isScreenInteractive':
          case 'setKeepScreenOn':
          case 'setTaskKeepAwake':
          case 'setShowWhenLocked':
          case 'startRoutineForegroundService':
          case 'stopRoutineForegroundService':
          case 'releaseWakeLock':
          case 'updateStopOverlay':
          case 'pressHome':
          case 'lockScreen':
          case 'canScheduleExactAlarms':
          case 'cancelRoutineAlarm':
          case 'syncTriggerIndex':
            return true;
          default:
            return false;
        }
      });

      const routine = AutonomousRoutine(
        id: 'skip_no_home_routine',
        name: 'Skip When Busy',
        description: '',
        personaId: 'general_assistant',
        goalPrompt: 'Run quietly',
        successCriteria: 'Done',
        isEnabled: true,
        activeUserPolicy: RoutineActiveUserPolicy.skip,
        triggers: [
          RoutineTrigger(
            id: 't_skip',
            type: BuiltinTriggerTypes.newNotification,
            isEnabled: true,
          ),
        ],
      );
      RoutineService().configureForTest(
        initialRoutines: const [routine],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      var executed = false;
      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          r, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          executed = true;
          return 'should not run';
        },
      );

      await RoutineSchedulerService().handleTriggerEvent(
        const TriggerEvent(
          triggerType: BuiltinTriggerTypes.newNotification,
          payload: {'package': 'com.whatsapp', 'title': 'Hi', 'text': 'Msg'},
        ),
      );
      for (int i = 0; i < 60 && TaskQueueService().isBusy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(executed, isFalse);
      expect(recordedCalls.any((c) => c.method == 'pressHome'), isFalse);
      expect(
        recordedCalls.any((c) => c.method == 'stopRoutineForegroundService'),
        isFalse,
      );
    });
  });
}
