import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/autonomous_routine.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/hitl_request.dart';
import 'package:private_agent/screens/settings_screen.dart';
import 'package:private_agent/screens/task_history_screen.dart';
import 'package:private_agent/services/action_handler.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/hitl_settings_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_ledger_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/shizuku_service.dart';
import 'package:private_agent/services/skill_memory_service.dart';
import 'package:private_agent/services/skill_router_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/services/task_history_logger.dart';
import 'package:private_agent/services/task_queue_service.dart';
import 'package:private_agent/services/telegram_service.dart';

class _StubTraceAiService extends AiService {
  final List<({String systemPrompt, String prompt})> calls = [];
  final Future<String> Function(
    String systemPrompt,
    String prompt,
    int callIndex,
  ) _asyncResponder;
  bool verboseTraceFlag;

  _StubTraceAiService(
    String Function(String systemPrompt, String prompt, int callIndex)
        responder, {
    this.verboseTraceFlag = false,
  }) : _asyncResponder = ((sys, prompt, idx) async =>
            responder(sys, prompt, idx));

  _StubTraceAiService.async(
    Future<String> Function(
      String systemPrompt,
      String prompt,
      int callIndex,
    ) responder, {
    this.verboseTraceFlag = false,
  }) : _asyncResponder = responder;

  @override
  bool get isConfigured => true;

  @override
  bool get enableVerbosePromptTrace => verboseTraceFlag;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    final idx = calls.length;
    calls.add((systemPrompt: systemPrompt, prompt: prompt));
    final content = await _asyncResponder(systemPrompt, prompt, idx);
    return AiResponse(content, 120);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const accessibilityChannel = MethodChannel('com.privateagent/accessibility');
  const notificationsChannel = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
  const permissionsChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );

  late Directory tempDir;
  late List<String> clickedTexts;
  late List<String> typedTexts;
  late List<String> logToNativeCalls;
  late bool Function(String text)? clickByTextOverride;
  late bool Function(String text)? typeTextOverride;
  late List<Map<String, dynamic>>? screenDumpOverride;
  late int pressBackCount;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('routine_skill_trace_test_');
    clickedTexts = [];
    typedTexts = [];
    logToNativeCalls = [];
    clickByTextOverride = null;
    typeTextOverride = null;
    screenDumpOverride = null;
    pressBackCount = 0;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (MethodCall call) async {
      return tempDir.path;
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationsChannel, (MethodCall call) async {
      return true;
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionsChannel, (MethodCall call) async {
      if (call.method == 'checkPermissionStatus') return 0;
      return null;
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
      switch (call.method) {
        case 'isServiceRunning':
        case 'isScreenInteractive':
        case 'setKeepScreenOn':
        case 'setTaskKeepAwake':
        case 'setShowWhenLocked':
        case 'pressHome':
        case 'scroll':
        case 'swipe':
        case 'wakeScreen':
        case 'dismissKeyguard':
          return true;
        case 'pressBack':
          pressBackCount++;
          return true;
        case 'logToNative':
          final msg = (call.arguments as Map?)?['message']?.toString() ?? '';
          logToNativeCalls.add(msg);
          return true;
        case 'clickByText':
          final text = (call.arguments as Map?)?['text']?.toString() ?? '';
          clickedTexts.add(text);
          return clickByTextOverride?.call(text) ?? true;
        case 'typeText':
          final text = (call.arguments as Map?)?['text']?.toString() ?? '';
          typedTexts.add(text);
          return typeTextOverride?.call(text) ?? true;
        case 'isKeyguardLocked':
        case 'isNotificationAccessEnabled':
        case 'checkOverlayPermission':
          return false;
        case 'isIgnoringBatteryOptimizations':
        case 'canScheduleExactAlarms':
        case 'canUseFullScreenIntent':
          return true;
        case 'checkNativePermissions':
          return <String, bool>{
            'android.permission.RECEIVE_SMS': false,
            'android.permission.READ_CALL_LOG': false,
          };
        case 'getCurrentPackage':
          return 'com.example.target';
        case 'dumpScreen':
          return screenDumpOverride ??
              [
                {
                  'text': 'Submit Report',
                  'contentDescription': '',
                  'className': 'android.widget.Button',
                  'isClickable': true,
                  'isEditable': false,
                  'isScrollable': false,
                  'bounds': {'left': 100, 'top': 500, 'right': 400, 'bottom': 600},
                  'index': 0,
                  'depth': 1,
                },
                {
                  'text': 'Battery 92 percent',
                  'contentDescription': '',
                  'className': 'android.widget.TextView',
                  'isClickable': false,
                  'isEditable': false,
                  'isScrollable': false,
                  'bounds': {'left': 0, 'top': 0, 'right': 200, 'bottom': 40},
                  'index': 1,
                  'depth': 1,
                },
              ];
        default:
          return null;
      }
    });

    PersonaMemoryService().configureForTest(
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    RoutineService().configureForTest(
      initialRoutines: const [],
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    TaskQueueService().configureForTest(
      startupDelayGenerator: () => Duration.zero,
    );
    await RoutineLedgerService().clearLedger();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionsChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('SkillRouterService Required Param Validation & Diagnostics', () {
    test('rejects skill match when required parameters are missing and exposes diagnostic', () async {
      final sendSkill = CustomSkill(
        id: 'whatsapp_send',
        name: 'Send WhatsApp Message',
        description: 'Sends a message to a specific recipient',
        triggerKeywords: ['whatsapp', 'message'],
        parameters: [
          SkillParameter(
            name: 'recipient',
            description: 'Contact name',
            isRequired: true,
          ),
          SkillParameter(
            name: 'message',
            description: 'Text to send',
            isRequired: true,
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Type {recipient} and send {message}',
            actionTypeHint: SkillActionTypes.typeText,
          ),
        ],
      );

      final ai = _StubTraceAiService((sys, prompt, _) {
        return jsonEncode({
          'matched_skill_id': 'whatsapp_send',
          'confidence': 0.91,
          'parameters': {},
        });
      });

      SkillRoutingDiagnostic? capturedDiag;
      final match = await SkillRouterService(ai).routeTaskWithSkills(
        'Open WhatsApp and check unread chats',
        [sendSkill],
        onDiagnostic: (d) => capturedDiag = d,
      );

      expect(match, isNull);
      expect(capturedDiag, isNotNull);
      expect(capturedDiag!.offeredSkillNames, ['Send WhatsApp Message']);
      expect(
        capturedDiag!.rejectionReason,
        contains('missing or placeholder required parameter(s) recipient, message'),
      );
    });

    test('rejects whatsapp_send when router fills placeholder values on open-ended inbox routine', () async {
      final sendSkill = CustomSkill(
        id: 'whatsapp_send',
        name: 'Send WhatsApp Message',
        description: 'Sends a message to a specific recipient',
        triggerKeywords: ['whatsapp', 'message'],
        parameters: [
          SkillParameter(
            name: 'recipient',
            description: 'Contact name',
            isRequired: true,
          ),
          SkillParameter(
            name: 'message',
            description: 'Text to send',
            isRequired: true,
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Type {recipient} and send {message}',
            actionTypeHint: SkillActionTypes.typeText,
          ),
        ],
      );

      final ai = _StubTraceAiService((sys, prompt, _) {
        return jsonEncode({
          'matched_skill_id': 'whatsapp_send',
          'confidence': 0.94,
          'parameters': {
            'recipient': 'unread',
            'message': 'polite reply',
          },
        });
      });

      SkillRoutingDiagnostic? capturedDiag;
      final match = await SkillRouterService(ai).routeTaskWithSkills(
        'Open WhatsApp. Look for chats with unread messages and auto-respond politely.',
        [sendSkill],
        onDiagnostic: (d) => capturedDiag = d,
      );

      expect(match, isNull);
      expect(capturedDiag, isNotNull);
      expect(
        capturedDiag!.rejectionReason,
        contains('missing or placeholder required parameter(s) recipient, message'),
      );
    });
  });

  group('Routine Skill Injection, Action History, Compression & Trace Visibility', () {
    test('routine matches Persona-scoped skill, injects recipe + history, uses compressed screen, skips bogus ledger, and records debug trace', () async {
      final scopedReportSkill = CustomSkill(
        id: 'daily_report_skill',
        name: 'Submit Daily Report',
        description: 'Taps Submit Report and verifies confirmation.',
        triggerKeywords: ['daily report', 'submit report'],
        parameters: [
          SkillParameter(
            name: 'report_tag',
            description: 'Report tag',
            isRequired: true,
            defaultValue: 'ops-daily',
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Click "Submit Report" for {report_tag}.',
            expectedElementHint: 'Submit Report',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Type summary tag "{report_tag}" into Search box.',
            actionTypeHint: SkillActionTypes.typeText,
          ),
        ],
      );
      final unassignedSkill = CustomSkill(
        id: 'finance_export',
        name: 'Export Invoices',
        description: 'Unassigned skill',
        steps: [
          RecipeStep(stepNumber: 1, instruction: 'Open Invoices'),
        ],
      );

      CustomSkillService().configureForTest(
        initialSkills: [scopedReportSkill, unassignedSkill],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );
      PersonaService().configureForTest(
        initialPersonas: [
          AgentPersona(
            id: 'ops_persona',
            name: 'Ops Specialist',
            description: 'Handles operational reporting routines',
            systemPromptModifier: 'Always verify submission before finishing.',
            assignedSkillIds: ['daily_report_skill'],
          ),
        ],
        activePersonaId: 'ops_persona',
        isAutoPersonaMode: false,
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      final ai = _StubTraceAiService(
        (sys, prompt, idx) {
          if (sys.contains('Persona Memory Extractor')) {
            return jsonEncode({'should_remember': false});
          }
          if (sys.contains('task intent router')) {
            expect(prompt, contains('daily_report_skill'));
            expect(prompt, isNot(contains('finance_export')));
            return jsonEncode({
              'matched_skill_id': 'daily_report_skill',
              'confidence': 0.95,
              'parameters': {'report_tag': 'EOD-Ops'},
            });
          }
          if (sys.contains('evaluation auditor')) {
            return jsonEncode({
              'criteria_met': true,
              'reasoning': 'Daily report submitted and tag typed.',
            });
          }
          if (prompt.contains('Step 1/')) {
            return jsonEncode({
              'action': 'click_text',
              'params': {'text': 'Submit Report'},
              'reasoning': 'Clicking Submit Report per recipe step 1',
            });
          }
          return jsonEncode({
            'action': 'type_text',
            'params': {'text': 'EOD-Ops', 'field_hint': 'Search'},
            'reasoning': 'Typing tag per recipe step 2',
          });
        },
        verboseTraceFlag: true,
      );

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      const routine = AutonomousRoutine(
        id: 'ops_daily_routine',
        name: 'Daily Ops Report',
        description: 'Runs daily report submission',
        personaId: 'ops_persona',
        goalPrompt: 'Submit daily report with tag EOD-Ops',
        successCriteria: 'Daily report submitted',
        guardrails: RoutineGuardrails(maxStepsPerRun: 6),
      );

      final result = await executor.executeAutonomousRoutine(routine);
      expect(result, 'Done.');
      expect(clickedTexts, ['Submit Report']);
      expect(typedTexts, ['EOD-Ops']);

      // Router + Step 1 + Step 2 + Final Evaluator (skipped mid-recipe; exclude async memory reflection)
      final execCalls = ai.calls
          .where((c) => !c.systemPrompt.contains('Persona Memory Extractor'))
          .toList();
      expect(execCalls.length, 4);
      final step1Prompt = execCalls[1].prompt;
      final step2Prompt = execCalls[2].prompt;
      final evalPrompt = execCalls[3].prompt;

      // Recipe directive & persona injected
      expect(step1Prompt, contains('ACTIVE SKILL RECIPE: "Submit Daily Report"'));
      expect(step1Prompt, contains('[CURRENT] 1. Click "Submit Report" for EOD-Ops.'));
      expect(step1Prompt, contains('PERSONA INSTRUCTIONS (Ops Specialist):'));
      // Compressed screen filtered battery clutter and formatted compactly
      expect(step1Prompt, contains('APP: com.example.target'));
      expect(step1Prompt, isNot(contains('Battery 92 percent')));

      // Step 2 shows Step 1 DONE and EXECUTED ACTIONS SO FAR
      expect(step2Prompt, contains('[DONE] 1. Click "Submit Report" for EOD-Ops.'));
      expect(step2Prompt, contains('[CURRENT] 2. Type summary tag "EOD-Ops" into Search box.'));
      expect(step2Prompt, contains('EXECUTED ACTIONS SO FAR:'));
      expect(step2Prompt, contains('Click "Submit Report" -> succeeded'));

      // Evaluator also receives recent action history
      expect(evalPrompt, contains('RECENT ACTIONS TAKEN:'));

      // Search / non-messaging routine did not pollute RoutineLedgerService
      await Future.delayed(const Duration(milliseconds: 20));
      expect(
        RoutineLedgerService().getRecentEntries(routineId: 'ops_daily_routine'),
        isEmpty,
      );

      // Verify native verbose logs fired
      expect(
        logToNativeCalls.any((m) => m.contains('ROUTINE_PROMPT_STEP_1')),
        isTrue,
      );

      // Verify TaskHistoryLogger stored structured skill + debug diagnostics
      final history = await TaskHistoryLogger.readHistory();
      expect(history.length, 1);
      final trace = history.first['trace'] as List<dynamic>;
      final startEntry = trace.first as Map<String, dynamic>;
      expect(startEntry['run_duration_ms'], isA<int>());
      expect(startEntry['total_llm_duration_ms'], isA<int>());

      final routerEntry = trace.firstWhere(
        (t) => t is Map && t['matched_skill_id'] == 'daily_report_skill',
      ) as Map<String, dynamic>;
      expect(routerEntry['execution_mode'], 'autonomous_routine');
      expect(routerEntry['matched_skill_name'], 'Submit Daily Report');
      expect(routerEntry['debug'], isA<Map>());
      expect(
        (routerEntry['debug'] as Map<String, dynamic>)['llm_duration_ms'],
        isA<int>(),
      );

      final step1Entry = trace.firstWhere(
        (t) => t is Map && t['step'] == 1,
      ) as Map<String, dynamic>;
      final step1Debug = step1Entry['debug'] as Map<String, dynamic>;
      expect(step1Debug['prompt'], contains('ACTIVE SKILL RECIPE'));
      expect(step1Debug['recipe_directive'], contains('Submit Daily Report'));
      expect(step1Debug['screen_dump'], contains('APP: com.example.target'));
      expect(step1Debug['raw_response'], contains('click_text'));
      expect(step1Debug['llm_duration_ms'], isA<int>());
      expect(
        step1Debug['injected_sections'],
        containsAll(['persona', 'skill_recipe']),
      );

      final evalEntry = trace.firstWhere(
        (t) => t is Map && t['action'] == 'evaluator_check',
      ) as Map<String, dynamic>;
      expect(
        (evalEntry['debug'] as Map<String, dynamic>)['llm_duration_ms'],
        isA<int>(),
      );
    });

    test('routine retries malformed JSON and triggers RecoveryEngine on action failure', () async {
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
            description: 'Default',
            isDefault: true,
          ),
        ],
        activePersonaId: 'general_assistant',
        isAutoPersonaMode: false,
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      var attempt = 0;
      clickByTextOverride = (text) {
        attempt++;
        return attempt >= 2; // Fail on first click so RecoveryEngine runs
      };

      final ai = _StubTraceAiService((sys, prompt, idx) {
        if (sys.contains('evaluation auditor')) {
          return jsonEncode({'criteria_met': false, 'reasoning': 'Still pending'});
        }
        // Step 1 call 0 -> malformed JSON; retry call 1 -> click_text (which fails)
        if (idx == 0) return 'not valid json at all';
        if (idx == 1) {
          return jsonEncode({
            'action': 'click_text',
            'params': {'text': 'Submit Report'},
            'reasoning': 'Try clicking submit',
          });
        }
        return jsonEncode({
          'action': 'done',
          'is_complete': true,
          'reasoning': 'Recovered and done',
          'final_response': 'Completed after recovery.',
        });
      });

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      const routine = AutonomousRoutine(
        id: 'recovery_test',
        name: 'Recovery Test Routine',
        description: 'Tests retry and recovery',
        personaId: 'general_assistant',
        goalPrompt: 'Tap Submit Report',
        successCriteria: 'Submitted',
      );

      final result = await executor.executeAutonomousRoutine(routine);
      expect(result, 'Completed after recovery.');
      expect(clickedTexts, ['Submit Report']);
    });

    test('logs Cancelled entry with partial steps and in-flight debug trace when stopped mid-LLM call', () async {
      final sendSkill = CustomSkill(
        id: 'daily_report_skill',
        name: 'Submit Daily Report',
        description: 'Taps Submit Report and types confirmation.',
        triggerKeywords: ['daily report', 'submit report'],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Click "Submit Report".',
            expectedElementHint: 'Submit Report',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Type "Done" in confirmation.',
            actionTypeHint: SkillActionTypes.typeText,
          ),
        ],
      );

      CustomSkillService().configureForTest(
        initialSkills: [sendSkill],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );
      PersonaService().configureForTest(
        initialPersonas: [
          AgentPersona(
            id: 'general_assistant',
            name: 'General Assistant',
            description: 'Default',
            assignedSkillIds: ['daily_report_skill'],
            isDefault: true,
          ),
        ],
        activePersonaId: 'general_assistant',
        isAutoPersonaMode: false,
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      final step2Started = Completer<void>();
      final step2Gate = Completer<String>();
      final ai = _StubTraceAiService.async((sys, prompt, idx) async {
        if (idx == 0) {
          return jsonEncode({
            'matched_skill_id': 'daily_report_skill',
            'confidence': 0.96,
            'parameters': {},
          });
        }
        if (idx == 1) {
          return jsonEncode({
            'action': 'click_text',
            'params': {'text': 'Submit Report'},
            'reasoning': 'Clicking Submit Report on step 1',
          });
        }
        if (!step2Started.isCompleted) {
          step2Started.complete();
        }
        return step2Gate.future;
      }, verboseTraceFlag: true);

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      const routine = AutonomousRoutine(
        id: 'cancel_mid_llm_test',
        name: 'Cancel Mid-LLM Routine',
        description: 'Verifies TaskHistory persistence when floating Stop hits mid-call',
        personaId: 'general_assistant',
        goalPrompt: 'Submit daily report now',
        successCriteria: 'Report submitted',
      );

      final runFuture = executor.executeAutonomousRoutine(routine);
      await step2Started.future;
      executor.cancel();
      final result = await runFuture;
      if (!step2Gate.isCompleted) {
        step2Gate.complete('{}');
      }

      expect(result, 'Routine cancelled.');
      final history = await TaskHistoryLogger.readHistory();
      expect(history.length, 1);
      expect(history.first['status'], 'Cancelled');
      expect(history.first['steps_taken'], 1);

      final trace = history.first['trace'] as List<dynamic>;
      expect(
        trace.any((t) => t is Map && t['step'] == 1 && t['status'] == 'success'),
        isTrue,
      );
      final cancelEntry = trace.last as Map<String, dynamic>;
      expect(cancelEntry['info'], contains('Routine stopped by user during step 2'));
      final cancelDebug = cancelEntry['debug'] as Map<String, dynamic>?;
      expect(cancelDebug, isNotNull);
      expect(cancelDebug!['matched_skill_name'], 'Submit Daily Report');
      expect(cancelDebug['prompt'], contains('[CURRENT] 2.'));
      expect(cancelDebug['screen_dump'], contains('APP: com.example.target'));
      expect(cancelDebug['llm_duration_ms'], isA<int>());
    });

    test('does not advance recipe step on scroll and blocks identical repeated actions', () async {
      final sendSkill = CustomSkill(
        id: 'daily_report_skill',
        name: 'Submit Daily Report',
        description: 'Taps Submit Report then Confirm.',
        triggerKeywords: ['daily report'],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Click "Submit Report".',
            expectedElementHint: 'Submit Report',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Click "Confirm".',
            expectedElementHint: 'Confirm',
            actionTypeHint: SkillActionTypes.clickText,
          ),
        ],
      );

      CustomSkillService().configureForTest(
        initialSkills: [sendSkill],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );
      PersonaService().configureForTest(
        initialPersonas: [
          AgentPersona(
            id: 'general_assistant',
            name: 'General Assistant',
            description: 'Default',
            assignedSkillIds: ['daily_report_skill'],
            isDefault: true,
          ),
        ],
        activePersonaId: 'general_assistant',
        isAutoPersonaMode: false,
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      int actionTurn = 0;
      bool routed = false;
      final ai = _StubTraceAiService((sys, prompt, idx) {
        if (!routed) {
          routed = true;
          return jsonEncode({
            'matched_skill_id': 'daily_report_skill',
            'confidence': 0.95,
            'parameters': {},
          });
        }
        if (sys.contains('evaluation auditor')) {
          return jsonEncode({
            'criteria_met': false,
            'reasoning': 'Not yet complete',
          });
        }
        final turn = actionTurn++;
        if (turn == 0) {
          return jsonEncode({
            'action': 'scroll',
            'params': {'direction': 'down'},
            'reasoning': 'Scroll to find button',
          });
        }
        if (turn >= 1 && turn <= 4) {
          return jsonEncode({
            'action': 'click_text',
            'params': {'text': 'Submit Report'},
            'reasoning': 'Repeat clicking Submit Report',
          });
        }
        return jsonEncode({
          'action': 'done',
          'is_complete': true,
          'reasoning': 'Stopped repeating and finished',
          'final_response': 'Completed after loop guard.',
        });
      });

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      const routine = AutonomousRoutine(
        id: 'recipe_guard_test',
        name: 'Recipe & Loop Guard Routine',
        description: 'Ensures scroll keeps recipe step 1 and 4th repeat is blocked',
        personaId: 'general_assistant',
        goalPrompt: 'Run daily report',
        successCriteria: 'Done',
      );

      final result = await executor.executeAutonomousRoutine(routine);
      expect(result, 'Completed after loop guard.');

      final actionCalls = ai.calls
          .where(
            (c) =>
                !c.systemPrompt.contains('Persona Memory Extractor') &&
                !c.systemPrompt.contains('evaluation auditor'),
          )
          .toList();
      // Call 2 (after scroll on step 1) must still target recipe step 1
      expect(
        actionCalls[2].prompt,
        contains('[CURRENT] 1. Click "Submit Report".'),
      );
      // Call 3 (after matching click_text on step 1) advances to recipe step 2
      expect(actionCalls[3].prompt, contains('[CURRENT] 2. Click "Confirm".'));
      // Call 6 (after 4th identical click_text was blocked on step 5) warns LLM
      expect(
        actionCalls[6].prompt,
        contains('WARNING: You have failed 3 times in a row'),
      );

      final history = await TaskHistoryLogger.readHistory();
      expect(history.length, 1);
      final trace = history.first['trace'] as List<dynamic>;
      expect(
        trace.any(
          (t) =>
              t is Map &&
              (t['info']?.toString().contains('Blocked repeated click_text action') ??
                  false),
        ),
        isTrue,
      );
    });
  });

  group('AiService Verbose Trace Persistence, Settings Toggle & TaskHistoryScreen Diagnostics UI', () {
    test('AiService persists enableVerbosePromptTrace across init()', () async {
      final ai = AiService();
      await ai.init();
      expect(ai.enableVerbosePromptTrace, isFalse);

      await ai.saveAdvancedSettings(
        temperature: 0.7,
        maxTokens: 2048,
        useScreenCompression: true,
        useSystemPrompt: true,
        enableVerbosePromptTrace: true,
      );

      final reloaded = AiService();
      await reloaded.init();
      expect(reloaded.enableVerbosePromptTrace, isTrue);
    });

    testWidgets('SettingsScreen exposes Debug Prompt & Skill Trace toggle', (
      WidgetTester tester,
    ) async {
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
            description: 'Default',
            isDefault: true,
          ),
        ],
        activePersonaId: 'general_assistant',
        skipDiskIo: true,
      );

      final aiService = AiService();
      await aiService.init();
      final actionHandler = ActionHandler();
      final telegramService = TelegramService(actionHandler, aiService);

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(
            aiService: aiService,
            shizukuService: actionHandler.shizuku,
            screenAutomationService: actionHandler.screenAutomation,
            telegramService: telegramService,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollViewFinder = find.byType(SingleChildScrollView);
      final toggleFinder = find.text('Debug Prompt & Skill Trace');
      for (var i = 0; i < 15 && toggleFinder.hitTestable().evaluate().isEmpty; i++) {
        await tester.drag(scrollViewFinder, const Offset(0, -350));
        await tester.pumpAndSettle();
      }

      expect(toggleFinder.hitTestable(), findsOneWidget);
      await tester.ensureVisible(toggleFinder);
      await tester.pumpAndSettle();
      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();

      expect(aiService.enableVerbosePromptTrace, isTrue);
    });

    testWidgets('TaskHistoryScreen renders skill summary chips and expandable prompt diagnostics', (
      WidgetTester tester,
    ) async {
      await tester.runAsync(() => TaskHistoryLogger.logTask(
        'Submit daily report with tag EOD-Ops',
        'Success',
        240,
        1,
        [
          {
            'info': 'Matched Custom Skill: Submit Daily Report (llm, 2 steps)',
            'execution_mode': 'autonomous_routine',
            'persona_name': 'Ops Specialist',
            'matched_skill_name': 'Submit Daily Report',
            'match_source': 'llm',
            'scoped_skill_count': 1,
            'screen_compression': true,
            'run_duration_ms': 4200,
            'total_llm_duration_ms': 1850,
            'debug': {
              'offered_skills': ['Submit Daily Report'],
              'extracted_parameters': {'report_tag': 'EOD-Ops'},
              'llm_duration_ms': 430,
            },
            'timestamp': '2026-12-08T12:00:00.000Z',
          },
          {
            'step': 1,
            'action': 'click_text',
            'params': {'text': 'Submit Report'},
            'reasoning': 'Clicking Submit Report',
            'result': 'Click "Submit Report" succeeded',
            'status': 'success',
            'debug': {
              'injected_sections': ['persona', 'skill_recipe'],
              'recipe_directive': 'ACTIVE SKILL RECIPE: "Submit Daily Report"',
              'prompt': 'ROUTINE GOAL: Submit daily report with tag EOD-Ops',
              'screen_dump': 'APP: com.example.target',
              'raw_response': '{"action":"click_text"}',
              'tokens': 120,
              'llm_duration_ms': 1420,
            },
            'timestamp': '2026-12-08T12:00:02.000Z',
          },
        ],
      ));

      await tester.pumpWidget(
        const MaterialApp(
          home: TaskHistoryScreen(initialTabIndex: 0),
        ),
      );
      for (var i = 0;
          i < 25 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
          i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
      }
      await tester.pumpAndSettle();

      // Expand task history card
      await tester.tap(find.text('Submit daily report with tag EOD-Ops'));
      await tester.pumpAndSettle();

      expect(find.text('Autonomous Routine'), findsOneWidget);
      expect(find.text('Persona: Ops Specialist'), findsOneWidget);
      expect(find.text('Skill: Submit Daily Report (llm)'), findsOneWidget);
      expect(find.text('Run: 4.20s'), findsOneWidget);
      expect(find.text('LLM: 1.85s (avg 925ms, max 1.42s)'), findsOneWidget);
      expect(find.text('LLM 430ms'), findsOneWidget);
      expect(find.text('LLM 1.42s'), findsOneWidget);

      // Expand step diagnostics
      final diagFinder = find.text('Prompt, Skill & Screen Diagnostics');
      await tester.ensureVisible(diagFinder);
      await tester.pumpAndSettle();
      await tester.tap(diagFinder);
      await tester.pumpAndSettle();

      expect(find.text('PROMPT SENT TO LLM'), findsOneWidget);
      expect(find.text('SKILL RECIPE INJECTED'), findsOneWidget);
      expect(find.text('SCREEN DUMP'), findsOneWidget);
      expect(find.text('RAW LLM RESPONSE'), findsOneWidget);
      final copyDebugFinder = find.text('Copy Debug JSON');
      await tester.ensureVisible(copyDebugFinder);
      await tester.pumpAndSettle();
      expect(copyDebugFinder, findsOneWidget);
    });
  });

  group('Agentic HITL Tools Executor Safeguards', () {
    test('injects ask_human/notify_user tools only when HITL channel is active and records hitl debug section', () async {
      HitlSettingsService().configureForTest();
      await PersonaService().init();

      final disabledAi = _StubTraceAiService(
        (sys, prompt, idx) => jsonEncode({
          'action': 'done',
          'params': {},
          'reasoning': 'Done',
          'is_complete': true,
          'final_response': 'Completed without HITL',
        }),
        verboseTraceFlag: true,
      );
      final disabledExec = TaskExecutor(
        aiService: disabledAi,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );
      await disabledExec.executeTask('Read dashboard');
      expect(
        disabledAi.calls.every((c) => !c.systemPrompt.contains('ask_human')),
        isTrue,
      );
      expect(
        disabledAi.calls.every((c) => !c.systemPrompt.contains('notify_user')),
        isTrue,
      );

      final enabledAi = _StubTraceAiService(
        (sys, prompt, idx) => jsonEncode({
          'action': 'done',
          'params': {},
          'reasoning': 'Done',
          'is_complete': true,
          'final_response': 'Completed with HITL',
        }),
        verboseTraceFlag: true,
      );
      final enabledExec = TaskExecutor(
        aiService: enabledAi,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
        onHumanInputRequired: (_) async =>
            HumanInputResponse.answeredValue('ok', channel: 'in_app'),
        onNotifyHuman: (_) async => true,
        hitlChannelLabel: 'In-App',
      );
      await enabledExec.executeTask('Pay monthly bill');
      final stepCall = enabledAi.calls.firstWhere(
        (c) => c.systemPrompt.contains('You are a phone automation agent'),
      );
      expect(stepCall.systemPrompt, contains('ask_human'));
      expect(stepCall.systemPrompt, contains('notify_user'));

      final history = await TaskHistoryLogger.readHistory();
      final trace = history.first['trace'] as List<dynamic>;
      final stepEntry = trace.whereType<Map>().lastWhere(
            (e) => e['action'] == 'done',
          );
      final debug = stepEntry['debug'] as Map<String, dynamic>;
      expect(debug['injected_sections'], contains('hitl'));
    });

    test('ask_human redacts sensitive secrets from traces/history, skips SkillMemory caching, and supports notify_user + is_complete', () async {
      HitlSettingsService().configureForTest();
      await PersonaService().init();
      final ai = _StubTraceAiService(
        (sys, prompt, idx) {
          if (idx == 0) {
            return jsonEncode({
              'action': 'ask_human',
              'params': {
                'question': 'Enter OTP code',
                'input_type': 'text',
                'sensitive': true,
              },
              'reasoning': 'Need OTP from user',
              'is_complete': false,
            });
          }
          if (idx == 1) {
            return jsonEncode({
              'action': 'type_text',
              'params': {'text': '991420'},
              'reasoning': 'Typing user OTP',
              'is_complete': false,
            });
          }
          return jsonEncode({
            'action': 'notify_user',
            'params': {'message': 'Transfer submitted safely'},
            'reasoning': 'Notifying user of completion',
            'is_complete': true,
            'final_response': 'Transfer complete',
          });
        },
        verboseTraceFlag: true,
      );

      final notifications = <HumanNotificationRequest>[];
      final exec = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
        onHumanInputRequired: (req) async {
          expect(req.sensitive, isTrue);
          return HumanInputResponse.answeredValue('991420', channel: 'in_app');
        },
        onNotifyHuman: (req) async {
          notifications.add(req);
          return true;
        },
        hitlChannelLabel: 'In-App',
      );

      final outcome = await exec.executeTask('Verify OTP and send transfer');
      expect(outcome, 'Transfer complete');
      expect(notifications.length, 1);
      expect(notifications.first.message, 'Transfer submitted safely');
      // Live LLM step 2 saw the real OTP to type it
      expect(ai.calls[1].prompt, contains('HUMAN REPLY: 991420'));
      // Next prompt and persisted history/traces must NEVER leak the secret
      expect(typedTexts, contains('991420'));

      final history = await TaskHistoryLogger.readHistory();
      final encodedLatest = jsonEncode(history.first);
      expect(encodedLatest, isNot(contains('991420')));
      expect(encodedLatest, contains('[REDACTED'));

      // SkillMemory must NOT auto-save sessions that relied on ask_human
      expect(
        await SkillMemoryService().findSkill('Verify OTP and send transfer'),
        isNull,
      );
    });

    test('routine pauses maxDurationSeconds during ask_human wait, skips post-HITL evaluator, and returns hitl_timeout neutrally', () async {
      HitlSettingsService().configureForTest();
      await PersonaService().init();
      const routine = AutonomousRoutine(
        id: 'r_hitl_pause',
        name: 'HITL Pause Routine',
        description: 'Test paused timer',
        personaId: 'general_assistant',
        goalPrompt: 'Submit report after user input',
        successCriteria: 'Report submitted',
        guardrails: RoutineGuardrails(
          maxStepsPerRun: 5,
          maxDurationSeconds: 5,
        ),
        isEnabled: true,
      );

      final ai = _StubTraceAiService(
        (sys, prompt, idx) {
          if (idx == 0) {
            return jsonEncode({
              'action': 'ask_human',
              'params': {
                'question': 'Proceed with submission?',
                'input_type': 'confirm',
              },
              'reasoning': 'Need confirmation',
              'is_complete': false,
            });
          }
          if (idx == 1) {
            return jsonEncode({
              'action': 'ask_human',
              'params': {
                'question': 'Confirm final amount?',
                'input_type': 'confirm',
              },
              'reasoning': 'Ask second confirm',
              'is_complete': false,
            });
          }
          return jsonEncode({
            'action': 'done',
            'params': {},
            'reasoning': 'Timed out, wrapping up safely',
            'is_complete': true,
            'final_response': 'Skipped unconfirmed action safely.',
          });
        },
      );

      int askCallCount = 0;
      final exec = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
        onHumanInputRequired: (req) async {
          askCallCount++;
          if (askCallCount == 1) {
            // Longer than maxDurationSeconds (5s), yet active stopwatch is paused!
            await Future<void>.delayed(const Duration(milliseconds: 5150));
            return HumanInputResponse.approvedChoice(
              approved: true,
              channel: 'telegram',
              waitDurationMs: 5150,
            );
          }
          return HumanInputResponse.timedOut(
            channel: 'telegram',
            waitDurationMs: 60000,
          );
        },
        onNotifyHuman: (_) async => true,
        hitlChannelLabel: 'Telegram',
      );

      final res = await exec.executeAutonomousRoutine(routine);
      expect(res, 'Skipped unconfirmed action safely.');
      // Exact 3 loop LLM calls: no spurious evaluator call right after ask_human!
      final actionLoopCalls = ai.calls
          .where((c) => c.systemPrompt.contains('You are a phone automation agent'))
          .toList();
      final evaluatorCalls = ai.calls
          .where((c) => c.systemPrompt.contains('task evaluation auditor'))
          .toList();
      expect(actionLoopCalls.length, 3);
      expect(evaluatorCalls, isEmpty);
      expect(exec.lastRoutineOutcomeStatus, 'hitl_timeout');
    });

    test('type_text failure does not trigger press_back even with keyboard visible, warns after repeated failures, and evaluator retries malformed JSON', () async {
      CustomSkillService().configureForTest(
        initialSkills: const [],
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );
      await PersonaService().init();

      screenDumpOverride = [
        {
          'text': 'Type a message (Gboard keyboard)',
          'contentDescription': '',
          'className': 'android.widget.EditText',
          'isClickable': true,
          'isEditable': true,
          'isScrollable': false,
          'bounds': {'left': 50, 'top': 1800, 'right': 900, 'bottom': 1950},
          'index': 0,
          'depth': 1,
        },
      ];
      int typeAttempts = 0;
      typeTextOverride = (_) {
        typeAttempts++;
        return typeAttempts >= 3; // Fails on first two attempts, succeeds on 3rd
      };

      int evalAttempts = 0;
      final evalReasonings = <String>[];
      int stepCallCount = 0;
      String? thirdStepPrompt;

      final ai = _StubTraceAiService((sys, prompt, idx) {
        if (sys.contains('task evaluation auditor')) {
          evalAttempts++;
          if (evalAttempts == 1) {
            return 'Here is my analysis: not json at all';
          }
          if (evalAttempts == 2) {
            // Repaired seamlessly via parse retry
            return jsonEncode({
              'criteria_met': false,
              'reasoning': 'Message not typed yet.',
            });
          }
          if (evalAttempts == 3) {
            // Unquoted value repaired directly by extractJsonObject
            return '{\n  "criteria_met": false,\n  "reasoning": The response typing failed (Step 2) and no message was sent.\n}';
          }
          return jsonEncode({
            'criteria_met': true,
            'reasoning': 'Message typed successfully.',
          });
        }

        stepCallCount++;
        if (stepCallCount <= 2) {
          return jsonEncode({
            'action': 'type_text',
            'params': {'text': 'Sure, we can discuss.'},
            'reasoning': 'Type reply in chat',
            'is_complete': false,
          });
        }
        thirdStepPrompt ??= prompt;
        return jsonEncode({
          'action': 'type_text',
          'params': {'text': 'Sure, we can discuss.'},
          'reasoning': 'Focus and retry typing reply',
          'is_complete': false,
        });
      });

      const routine = AutonomousRoutine(
        id: 'type_recovery_eval_retry',
        name: 'WhatsApp Reply Routine',
        description: 'Tests type_text recovery without press_back and evaluator JSON resilience',
        personaId: 'general_assistant',
        goalPrompt: 'Reply to query on screen',
        successCriteria: 'Reply typed in field',
        guardrails: RoutineGuardrails(maxStepsPerRun: 6),
        isEnabled: true,
      );

      final exec = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
        onRoutineProgress: (u) {
          if (u.kind == 'evaluator' && u.reasoning != null) {
            evalReasonings.add(u.reasoning!);
          }
        },
      );

      final res = await exec.executeAutonomousRoutine(routine);
      expect(res, 'Done.');
      expect(pressBackCount, 0);
      expect(typeAttempts, 3);
      expect(thirdStepPrompt, contains('type_text has failed 2 time(s)'));
      expect(evalReasonings, contains('Message not typed yet.'));
      expect(
        evalReasonings,
        contains('The response typing failed (Step 2) and no message was sent.'),
      );
      expect(
        evalReasonings.any((r) => r.contains('FormatException')),
        isFalse,
      );
    });
  });
}
