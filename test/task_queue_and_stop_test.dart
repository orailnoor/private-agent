import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/autonomous_routine.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/hitl_request.dart';
import 'package:private_agent/screens/task_history_screen.dart';
import 'package:private_agent/services/action_handler.dart';
import 'package:private_agent/services/agent_runtime_service.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/hitl_settings_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_scheduler_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/shizuku_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/services/task_queue_service.dart';
import 'package:private_agent/services/telegram_service.dart';

class _RecordedHttpCall {
  final String endpoint;
  final Map<String, dynamic>? body;

  _RecordedHttpCall(this.endpoint, this.body);
}

class _StubTelegramHttpClient extends http.BaseClient {
  final List<_RecordedHttpCall> calls;
  int _msgSeq = 700;

  _StubTelegramHttpClient(this.calls);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final endpoint = request.url.pathSegments.isNotEmpty
        ? request.url.pathSegments.last
        : request.url.path;
    Map<String, dynamic>? bodyMap;
    if (request is http.Request && request.body.trim().isNotEmpty) {
      final decoded = jsonDecode(request.body);
      if (decoded is Map<String, dynamic>) bodyMap = decoded;
    }
    calls.add(_RecordedHttpCall(endpoint, bodyMap));
    _msgSeq++;
    return http.StreamedResponse(
      Stream<List<int>>.value(
        utf8.encode(
          jsonEncode({
            'ok': true,
            'result': {'message_id': _msgSeq},
          }),
        ),
      ),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

class _StubAiService extends AiService {
  final String Function(String systemPrompt, String prompt)? taskResponder;
  final String Function(String message)? chatResponder;
  final Future<String> Function(String message)? asyncChatResponder;

  _StubAiService({
    this.taskResponder,
    this.chatResponder,
    this.asyncChatResponder,
  });

  @override
  bool get isConfigured => true;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    final content = taskResponder != null
        ? taskResponder!(systemPrompt, prompt)
        : '{}';
    return AiResponse(content, 100);
  }

  @override
  Future<String> sendMessage(
    String message, {
    bool isAgentMode = true,
    String? systemPromptAppendix,
    double? temperatureOverride,
    String? memoryContext,
    String? ecosystemContext,
    List<Map<String, String>>? historyOverride,
  }) async {
    if (historyOverride != null) {
      historyOverride.add({'role': 'user', 'content': message});
    }
    final reply = asyncChatResponder != null
        ? await asyncChatResponder!(message)
        : (chatResponder != null ? chatResponder!(message) : 'OK');
    if (historyOverride != null) {
      historyOverride.add({'role': 'assistant', 'content': reply});
    }
    return reply;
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

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('task_queue_stop_test_');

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
        case 'updateStopOverlay':
        case 'showToast':
        case 'pressHome':
        case 'lockScreen':
        case 'wakeScreen':
        case 'dismissKeyguard':
          return true;
        case 'isKeyguardLocked':
        case 'isUserInteracting':
          return false;
        case 'consumePendingStop':
          return {'requested': false, 'clearQueue': false};
        case 'getCurrentPackage':
          return 'com.android.settings';
        case 'dumpScreen':
          return [
            {
              'text': 'Wi-Fi',
              'contentDescription': '',
              'className': 'android.widget.TextView',
              'isClickable': true,
              'isEditable': false,
              'isScrollable': false,
              'bounds': {'left': 0, 'top': 100, 'right': 400, 'bottom': 200},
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
      initialRoutines: const [
        AutonomousRoutine(
          id: 'r_alpha',
          name: 'Routine Alpha',
          description: 'First scheduled routine',
          personaId: 'general_assistant',
          goalPrompt: 'Run alpha check',
          successCriteria: 'Done',
          isEnabled: true,
        ),
        AutonomousRoutine(
          id: 'r_beta',
          name: 'Routine Beta',
          description: 'Second scheduled routine',
          personaId: 'general_assistant',
          goalPrompt: 'Run beta check',
          successCriteria: 'Done',
          isEnabled: true,
        ),
      ],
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

  group('TaskQueueService Serialization, Stacking & Random Startup Jitter', () {
    test('serializes concurrent tasks FIFO across sources and syncs Stop overlay', () async {
      final overlayEvents = <(bool, String?, int)>[];
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => const Duration(milliseconds: 5),
        stopOverlaySync: (visible, label, queued) async {
          overlayEvents.add((visible, label, queued));
        },
      );

      final order = <String>[];
      final queuedPositions = <int>[];
      int concurrent = 0;
      int maxConcurrent = 0;
      final firstStarted = Completer<void>();
      final releaseFirst = Completer<void>();

      final f1 = TaskQueueService().enqueue(
        title: 'Task A',
        source: QueuedTaskSource.homeChat,
        onQueued: queuedPositions.add,
        execute: () async {
          concurrent++;
          if (concurrent > maxConcurrent) maxConcurrent = concurrent;
          order.add('A');
          firstStarted.complete();
          await releaseFirst.future;
          concurrent--;
          return 'res_a';
        },
      );

      await firstStarted.future;

      final f2 = TaskQueueService().enqueue(
        title: 'Task B',
        source: QueuedTaskSource.routineScheduled,
        routineId: 'r_alpha',
        onQueued: queuedPositions.add,
        execute: () async {
          concurrent++;
          if (concurrent > maxConcurrent) maxConcurrent = concurrent;
          order.add('B');
          await Future.delayed(const Duration(milliseconds: 10));
          concurrent--;
          return 'res_b';
        },
      );

      // Duplicate routineId stacks FIFO in queue as designed
      final f3 = TaskQueueService().enqueue(
        title: 'Task C (duplicate routine)',
        source: QueuedTaskSource.routineScheduled,
        routineId: 'r_alpha',
        onQueued: queuedPositions.add,
        execute: () async {
          concurrent++;
          if (concurrent > maxConcurrent) maxConcurrent = concurrent;
          order.add('C');
          concurrent--;
          return 'res_c';
        },
      );

      expect(queuedPositions, [2, 3]);
      expect(TaskQueueService().queuedCount, 2);

      releaseFirst.complete();
      final results = await Future.wait([f1, f2, f3]);

      expect(results, ['res_a', 'res_b', 'res_c']);
      expect(order, ['A', 'B', 'C']);
      expect(maxConcurrent, 1);
      expect(TaskQueueService().isBusy, isFalse);
      expect(overlayEvents.last, (false, null, 0));
      expect(overlayEvents.any((e) => e.$1 == true && e.$3 == 2), isTrue);
    });

    test('defaultRandomStartupDelay stays bounded between 500ms and 2500ms', () {
      final q = TaskQueueService();
      for (int i = 0; i < 40; i++) {
        final d = q.defaultRandomStartupDelay();
        expect(d.inMilliseconds, greaterThanOrEqualTo(500));
        expect(d.inMilliseconds, lessThanOrEqualTo(2500));
      }
    });

    test('cancelCurrent stops only active task (including mid-jitter) and starts next queued task', () async {
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => const Duration(milliseconds: 200),
      );

      bool cancelledCallbackRan = false;
      final firstExecuted = Completer<void>();
      final firstGate = Completer<void>();
      final executionOrder = <String>[];

      final f1 = TaskQueueService().enqueue(
        title: 'Long Running Task',
        source: QueuedTaskSource.telegram,
        onCancel: () {
          cancelledCallbackRan = true;
          if (!firstGate.isCompleted) firstGate.complete();
        },
        execute: () async {
          executionOrder.add('1');
          firstExecuted.complete();
          await firstGate.future;
          return 'Task 1 stopped early';
        },
      );

      final f2 = TaskQueueService().enqueue(
        title: 'Queued Next Task',
        source: QueuedTaskSource.routineScheduled,
        execute: () async {
          executionOrder.add('2');
          return 'Task 2 finished';
        },
      );

      await firstExecuted.future;
      final cancelRes = TaskQueueService().cancelCurrent();
      expect(cancelRes.stoppedTitle, 'Long Running Task');
      expect(cancelRes.remainingQueuedCount, 1);
      expect(cancelRes.nextTaskTitle, 'Queued Next Task');
      expect(cancelledCallbackRan, isTrue);

      final results = await Future.wait([f1, f2]);
      expect(results, ['Task 1 stopped early', 'Task 2 finished']);
      expect(executionOrder, ['1', '2']);
    });

    test('cancelAll halts active task and flushes all waiting tasks', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      bool secondRan = false;

      final f1 = TaskQueueService().enqueue(
        title: 'Active Task',
        source: QueuedTaskSource.homeChat,
        onCancel: () {
          if (!release.isCompleted) release.complete();
        },
        execute: () async {
          started.complete();
          await release.future;
          return 'Active stopped';
        },
      );

      final f2 = TaskQueueService().enqueue(
        title: 'Queued Two',
        source: QueuedTaskSource.telegram,
        execute: () async {
          secondRan = true;
          return 'Should not run';
        },
      );

      final f3 = TaskQueueService().enqueue(
        title: 'Queued Three',
        source: QueuedTaskSource.routineScheduled,
        execute: () async => 'Should not run',
      );

      await started.future;
      final res = TaskQueueService().cancelAll();
      expect(res.stoppedTitle, 'Active Task');
      expect(res.clearedQueuedCount, 2);
      expect(res.remainingQueuedCount, 0);

      final outcomes = await Future.wait([f1, f2, f3]);
      expect(outcomes[0], 'Active stopped');
      expect(outcomes[1], 'Task cancelled (queue cleared).');
      expect(outcomes[2], 'Task cancelled (queue cleared).');
      expect(secondRan, isFalse);
      expect(TaskQueueService().isBusy, isFalse);
    });

    test('re-entrant enqueue inside active zone runs inline without deadlocking', () async {
      final result = await TaskQueueService().enqueue(
        title: 'Outer Task',
        source: QueuedTaskSource.telegram,
        execute: () async {
          final inner = await TaskQueueService().enqueue(
            title: 'Inner Nested Step',
            source: QueuedTaskSource.homeChat,
            execute: () async => 'inner_ok',
          );
          return 'outer:$inner';
        },
      );
      expect(result, 'outer:inner_ok');
    });

    test('cancelQueuedTasksForRoutine removes pending entries for a routine without stopping active task', () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      final fActive = TaskQueueService().enqueue(
        title: 'Active Routine A',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r_a',
        execute: () async {
          started.complete();
          await gate.future;
          return 'active_done';
        },
      );
      await started.future;

      final fQueuedA = TaskQueueService().enqueue(
        title: 'Queued Routine A',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r_a',
        execute: () async => 'should_not_run',
      );
      final fQueuedB = TaskQueueService().enqueue(
        title: 'Queued Routine B',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r_b',
        execute: () async => 'b_done',
      );

      final cancelled = TaskQueueService().cancelQueuedTasksForRoutine('r_a');
      expect(cancelled, 1);
      expect(TaskQueueService().queuedCount, 1);

      gate.complete();
      expect(await fActive, 'active_done');
      expect(await fQueuedA, 'Replaced by newer trigger.');
      expect(await fQueuedB, 'b_done');
    });
  });

  group('RoutineSchedulerService Queue Integration', () {
    test('concurrent routine triggers queue FIFO and execute sequentially', () async {
      final scheduler = RoutineSchedulerService();
      final ran = <String>[];
      final alphaStarted = Completer<void>();
      final releaseAlpha = Completer<void>();

      await scheduler.init(
        onExecuteRoutine: (routine, {wasLockedInitially = false}) async {
          ran.add(routine.id);
          if (routine.id == 'r_alpha') {
            alphaStarted.complete();
            await releaseAlpha.future;
          }
          return 'Done ${routine.id}';
        },
      );

      final f1 = scheduler.triggerRoutine(
        'r_alpha',
        isManual: true,
        triggerType: 'timer',
      );
      await alphaStarted.future;

      final betaQueued = Completer<int>();
      final f2 = scheduler.triggerRoutine(
        'r_beta',
        isManual: true,
        triggerType: 'notification',
        onQueued: (position) {
          if (!betaQueued.isCompleted) betaQueued.complete(position);
        },
      );

      expect(await betaQueued.future, 2);
      expect(TaskQueueService().queuedCount, 1);
      releaseAlpha.complete();

      final outcomes = await Future.wait([f1, f2]);
      expect(outcomes, ['Done r_alpha', 'Done r_beta']);
      expect(ran, ['r_alpha', 'r_beta']);
    });
  });

  group('Telegram Natural-Language Stop, /stop all, /queue & Queued Requests', () {
    test('parseStopIntent distinguishes stop/clear-queue phrases from normal queries', () {
      expect(TelegramService.parseStopIntent('/stop'), (clearQueue: false));
      expect(TelegramService.parseStopIntent('/stop@PrivateAgentBot'), (clearQueue: false));
      expect(TelegramService.parseStopIntent('stop'), (clearQueue: false));
      expect(TelegramService.parseStopIntent('Stop task!'), (clearQueue: false));
      expect(TelegramService.parseStopIntent('cancel task'), (clearQueue: false));
      expect(TelegramService.parseStopIntent('abort'), (clearQueue: false));

      expect(TelegramService.parseStopIntent('/stop all'), (clearQueue: true));
      expect(TelegramService.parseStopIntent('stop all'), (clearQueue: true));
      expect(TelegramService.parseStopIntent('clear queue'), (clearQueue: true));

      expect(TelegramService.parseStopIntent('how do I stop spam calls?'), isNull);
      expect(TelegramService.parseStopIntent('open spotify and play non stop music'), isNull);
    });

    test('natural-language "stop task" halts active task and starts next queued item, and /queue + /stop all clear all', () async {
      final httpCalls = <_RecordedHttpCall>[];
      final telegram = TelegramService(
        ActionHandler(),
        _StubAiService(),
        clientFactory: () => _StubTelegramHttpClient(httpCalls),
      )..configureForTest(botToken: 'TEST_TOKEN');

      final firstStarted = Completer<void>();
      final firstGate = Completer<void>();

      final f1 = TaskQueueService().enqueue(
        title: 'Messaging Task',
        source: QueuedTaskSource.telegram,
        onCancel: () {
          if (!firstGate.isCompleted) firstGate.complete();
        },
        execute: () async {
          firstStarted.complete();
          await firstGate.future;
          return 'Task cancelled.';
        },
      );

      final secondGate = Completer<void>();
      final f2 = TaskQueueService().enqueue(
        title: 'Routine Beta',
        source: QueuedTaskSource.routineScheduled,
        onCancel: () {
          if (!secondGate.isCompleted) secondGate.complete();
        },
        execute: () async {
          await secondGate.future;
          return 'Beta finished';
        },
      );

      final f3 = TaskQueueService().enqueue(
        title: 'Check Inbox',
        source: QueuedTaskSource.homeChat,
        execute: () async => 'Inbox checked',
      );

      await firstStarted.future;

      // 1. Inspect queue via /queue
      await telegram.handleIncomingMessageForTest('chat_q', '/queue', messageId: 'q1');
      final queueText = httpCalls.last.body?['text']?.toString() ?? '';
      expect(queueText, allOf(contains('Messaging Task'), contains('Routine Beta'), contains('Check Inbox')));

      // 2. Natural-language "stop task" stops ONLY Messaging Task and lets Routine Beta start
      await telegram.handleIncomingMessageForTest('chat_q', 'stop task', messageId: 'q2');
      final stopText = httpCalls.last.body?['text']?.toString() ?? '';
      expect(stopText, allOf(contains('Messaging Task'), contains('Routine Beta')));

      await f1;
      await Future.delayed(const Duration(milliseconds: 20));
      expect(TaskQueueService().activeTask?.title, 'Routine Beta');

      // 3. `/stop all` clears Routine Beta + waiting Check Inbox
      await telegram.handleIncomingMessageForTest('chat_q', '/stop all', messageId: 'q3');
      final stopAllText = httpCalls.last.body?['text']?.toString() ?? '';
      expect(stopAllText, allOf(contains('Routine Beta'), contains('cleared 1 queued')));

      await Future.wait([f2, f3]);
      expect(TaskQueueService().isBusy, isFalse);
    });

    test('concurrent Telegram automation request queues instead of rejecting when queue is busy', () async {
      final httpCalls = <_RecordedHttpCall>[];
      final fakeAi = _StubAiService(
        chatResponder: (msg) => jsonEncode({
          'action': 'execute_task',
          'params': {'goal': msg},
          'response': 'Running $msg',
        }),
        taskResponder: (_, __) => jsonEncode({
          'action': 'done',
          'params': {},
          'reasoning': 'Completed immediately.',
          'is_complete': true,
          'final_response': 'Email summary complete.',
        }),
      );
      final telegram = TelegramService(
        ActionHandler(),
        fakeAi,
        clientFactory: () => _StubTelegramHttpClient(httpCalls),
      )..configureForTest(botToken: 'TEST_TOKEN');

      final runningStarted = Completer<void>();
      final releaseRunning = Completer<void>();
      final bgTask = TaskQueueService().enqueue(
        title: 'Existing Background Routine',
        source: QueuedTaskSource.routineScheduled,
        execute: () async {
          runningStarted.complete();
          await releaseRunning.future;
          return 'Routine done';
        },
      );
      await runningStarted.future;

      // Incoming explicit-persona Telegram task while background routine is running
      final tgFuture = telegram.handleIncomingMessageForTest(
        'chat_q2',
        '@General Assistant summarize unread emails',
        messageId: 'q_msg_2',
      );

      for (int i = 0;
          i < 100 &&
              !httpCalls.any(
                (c) =>
                    c.endpoint == 'sendMessage' &&
                    (c.body?['text']?.toString().contains('position `#2`') ?? false),
              );
          i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }

      expect(
        httpCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              (c.body?['text']?.toString().contains('position `#2`') ?? false),
        ),
        isTrue,
      );

      releaseRunning.complete();
      await Future.wait([bgTask, tgFuture]);

      expect(
        httpCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              (c.body?['text']?.toString().contains('Email summary complete.') ?? false),
        ),
        isTrue,
      );
    });
  });

  group('TaskExecutor Cancellable Delays', () {
    test('TaskExecutor.cancel() aborts mid-step delay immediately', () async {
      final neverEndingAi = _StubAiService(
        taskResponder: (_, __) => jsonEncode({
          'action': 'wait',
          'params': {},
          'reasoning': 'Wait step.',
          'is_complete': false,
        }),
      );
      final executor = TaskExecutor(
        aiService: neverEndingAi,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      final sw = Stopwatch()..start();
      final future = executor.executeTask('Wait on screen');
      await Future.delayed(const Duration(milliseconds: 60));
      executor.cancel();
      final result = await future;
      sw.stop();

      expect(result, contains('cancelled'));
      // Normally step 0 waits 1200ms before reading screen; cancel breaks immediately
      expect(sw.elapsedMilliseconds, lessThan(900));
    });

    test('pre-queue Stop aborts Telegram confirmation and in-flight AI planning before task enqueues', () async {
      final httpCalls = <_RecordedHttpCall>[];
      final aiGate = Completer<String>();

      final ai = _StubAiService(
        asyncChatResponder: (_) => aiGate.future,
      );
      final actionHandler = ActionHandler();
      final telegram = TelegramService(
        actionHandler,
        ai,
        clientFactory: () => _StubTelegramHttpClient(httpCalls),
        confirmationTimeout: const Duration(milliseconds: 120),
      )..configureForTest(
          botToken: 'TEST_TOKEN',
          autoProceedOnTimeout: true,
        );

      // Case A: Cancel during Persona Confirmation wait (even with autoProceedOnTimeout: true)
      final msgA = telegram.handleIncomingMessageForTest(
        'chat_stop_a',
        'send a whatsapp message to Alice',
        messageId: 'pre_a',
      );
      for (int i = 0;
          i < 100 &&
              !httpCalls.any(
                (c) =>
                    c.endpoint == 'sendMessage' &&
                    (c.body?['text']?.toString().contains('Persona Auto-Selected') ?? false),
              );
          i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }

      // Simulate native floating Stop pill tap -> RoutineSchedulerService().cancelActiveRoutine()
      RoutineSchedulerService().cancelActiveRoutine(clearQueue: false);
      await msgA;

      expect(TaskQueueService().isBusy, isFalse);
      expect(
        httpCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              (c.body?['text']?.toString().contains('cancelled from device') ?? false),
        ),
        isTrue,
      );

      // Case B: Cancel while pre-queue AiService.sendMessage is still in-flight
      final msgB = telegram.handleIncomingMessageForTest(
        'chat_stop_b',
        '@General Assistant open settings and check wifi',
        messageId: 'pre_b',
      );
      await Future.delayed(const Duration(milliseconds: 30));
      RoutineSchedulerService().cancelActiveRoutine(clearQueue: false);
      await msgB;

      // Even if the stale AI HTTP call later resolves with execute_task, it must NOT enqueue or execute
      aiGate.complete(
        jsonEncode({
          'action': 'execute_task',
          'params': {'goal': 'should never run'},
          'response': 'Late response',
        }),
      );
      await Future.delayed(const Duration(milliseconds: 30));
      expect(TaskQueueService().isBusy, isFalse);
      telegram.dispose();
    });

    test('cancelQueuedTask removes only targeted queued item and preserves FIFO order', () async {
      final t1Started = Completer<void>();
      final t1Gate = Completer<void>();
      final ran = <String>[];

      final f1 = TaskQueueService().enqueue(
        title: 'First Active',
        source: QueuedTaskSource.telegram,
        execute: () async {
          ran.add('1');
          t1Started.complete();
          await t1Gate.future;
          return 'first_ok';
        },
      );
      await t1Started.future;

      final f2 = TaskQueueService().enqueue(
        title: 'Second To Cancel',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          ran.add('2');
          return 'second_ok';
        },
      );
      final f3 = TaskQueueService().enqueue(
        title: 'Third Keeps Running',
        source: QueuedTaskSource.routineScheduled,
        execute: () async {
          ran.add('3');
          return 'third_ok';
        },
      );

      final queued = TaskQueueService().queuedTasks;
      expect(queued.map((e) => e.title).toList(), [
        'Second To Cancel',
        'Third Keeps Running',
      ]);

      final cancelled = TaskQueueService().cancelQueuedTask(queued.first.id);
      expect(cancelled, isTrue);
      expect(await f2, 'Task cancelled by user.');
      expect(TaskQueueService().queuedTasks.map((e) => e.title).toList(), [
        'Third Keeps Running',
      ]);

      t1Gate.complete();
      expect(await f1, 'first_ok');
      expect(await f3, 'third_ok');
      expect(ran, ['1', '3']);
    });
  });

  group('Skill Over-Execution, Confirmation Cancellation & Stop Overlay Sync', () {
    void installMockAccessibility({
      required List<String> clickedTexts,
      required List<List<double>> clickedCoords,
      bool Function(String text)? clickByTextResult,
    }) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
        switch (call.method) {
          case 'ping':
          case 'logToNative':
          case 'isServiceRunning':
          case 'isScreenInteractive':
          case 'wakeScreen':
          case 'dismissKeyguard':
          case 'setShowWhenLocked':
          case 'setKeepScreenOn':
          case 'setTaskKeepAwake':
          case 'updateStopOverlay':
          case 'stopRoutineForegroundService':
          case 'startRoutineForegroundService':
          case 'launchPackage':
            return true;
          case 'isKeyguardLocked':
            return false;
          case 'getCurrentPackage':
            return 'com.whatsapp';
          case 'dumpScreen':
            return [
              {
                'index': 0,
                'text': '',
                'contentDescription': 'Message',
                'className': 'android.widget.EditText',
                'isClickable': true,
                'isEditable': true,
                'isScrollable': false,
                'bounds': {'left': 100, 'top': 2100, 'right': 850, 'bottom': 2200},
              },
              {
                'index': 1,
                'text': 'Send',
                'contentDescription': 'Send',
                'className': 'android.widget.ImageButton',
                'isClickable': true,
                'isEditable': false,
                'isScrollable': false,
                'bounds': {'left': 920, 'top': 2100, 'right': 1040, 'bottom': 2200},
              },
              {
                'index': 2,
                'text': '',
                'contentDescription': 'Send a voice message',
                'className': 'android.widget.ImageButton',
                'isClickable': true,
                'isEditable': false,
                'isScrollable': false,
                'bounds': {'left': 920, 'top': 2100, 'right': 1040, 'bottom': 2200},
              },
            ];
          case 'clickByText':
            final args = Map<String, dynamic>.from(call.arguments as Map);
            final text = args['text']?.toString() ?? '';
            clickedTexts.add(text);
            return clickByTextResult != null ? clickByTextResult(text) : true;
          case 'clickAt':
            final args = Map<String, dynamic>.from(call.arguments as Map);
            clickedCoords.add([
              (args['x'] as num).toDouble(),
              (args['y'] as num).toDouble(),
            ]);
            return true;
          case 'typeText':
          case 'pressBack':
          case 'pressHome':
          case 'pressEnter':
          case 'scroll':
          case 'swipe':
            return true;
          case 'showToast':
            return null;
          default:
            return null;
        }
      });
    }

    test('blocks duplicate post-recipe Send/Voice click_text after final skill step completes', () async {
      final clickedTexts = <String>[];
      final clickedCoords = <List<double>>[];
      installMockAccessibility(
        clickedTexts: clickedTexts,
        clickedCoords: clickedCoords,
      );

      final prompts = <String>[];
      var aiCalls = 0;
      final ai = _StubAiService(
        taskResponder: (systemPrompt, prompt) {
          prompts.add(prompt);
          aiCalls++;
          if (aiCalls == 1) {
            return jsonEncode({
              'action': 'click_text',
              'params': {'text': 'Send'},
              'reasoning': 'Tap Send to deliver message',
            });
          }
          // Simulate an over-eager LLM trying to tap WhatsApp's replacement
          // Voice/Mic button at the bottom-right after Send already ran.
          return jsonEncode({
            'action': 'click_text',
            'params': {'text': 'Send a voice message'},
            'reasoning': 'Tap send button again',
          });
        },
      );

      final skill = CustomSkill(
        id: 'wa_send_test',
        name: 'Send WhatsApp Message',
        description: 'Send WhatsApp text message',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Tap the Send button to send "{message}"',
            targetAppPackage: 'com.whatsapp',
            expectedElementHint: 'Send',
            actionTypeHint: SkillActionTypes.clickText,
          ),
        ],
      );

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      final result = await executor.executeTask(
        'Send WhatsApp message Hi to Alice',
        sandboxSkill: skill,
        sandboxParameters: {'recipient': 'Alice', 'message': 'Hi'},
      );

      expect(result.toLowerCase(), contains('complet'));
      expect(aiCalls, 2);
      expect(prompts[1], contains('ACTIVE SKILL RECIPE'));
      expect(prompts[1], contains('COMPLETE'));
      expect(prompts[1], contains('EXECUTED ACTIONS SO FAR'));
      expect(clickedTexts, ['Send']);
    });

    test('blocks duplicate post-recipe nearby click_at repeat on Send location', () async {
      final clickedTexts = <String>[];
      final clickedCoords = <List<double>>[];
      installMockAccessibility(
        clickedTexts: clickedTexts,
        clickedCoords: clickedCoords,
      );

      var aiCalls = 0;
      final ai = _StubAiService(
        taskResponder: (systemPrompt, prompt) {
          aiCalls++;
          if (aiCalls == 1) {
            return jsonEncode({
              'action': 'click_at',
              'params': {'x': 980, 'y': 2150},
              'reasoning': 'Tap Send button',
            });
          }
          return jsonEncode({
            'action': 'click_at',
            'params': {'x': 984, 'y': 2153},
            'reasoning': 'Tap bottom-right button again',
          });
        },
      );

      final skill = CustomSkill(
        id: 'wa_send_coord_test',
        name: 'Send WhatsApp Message',
        description: 'Send WhatsApp text message',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Tap the Send button',
            targetAppPackage: 'com.whatsapp',
            expectedElementHint: 'Send',
            actionTypeHint: SkillActionTypes.clickAt,
          ),
        ],
      );

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      final result = await executor.executeTask(
        'Send WhatsApp message Hello to Alice',
        sandboxSkill: skill,
        sandboxParameters: {'recipient': 'Alice', 'message': 'Hello'},
      );

      expect(result.toLowerCase(), contains('complet'));
      expect(aiCalls, 2);
      expect(clickedCoords, [
        [980.0, 2150.0],
      ]);
    });

    test('executor cancel() aborts immediately while onConfirmationRequired is pending and deduplicates per-step prompts', () async {
      final clickedTexts = <String>[];
      final clickedCoords = <List<double>>[];
      installMockAccessibility(
        clickedTexts: clickedTexts,
        clickedCoords: clickedCoords,
      );

      final confirmationShown = Completer<String>();
      final neverCompletes = Completer<bool>();
      addTearDown(() {
        if (!neverCompletes.isCompleted) neverCompletes.complete(false);
      });

      var aiCalls = 0;
      final executor = TaskExecutor(
        aiService: _StubAiService(
          taskResponder: (_, __) {
            aiCalls++;
            return jsonEncode({
              'action': 'done',
              'params': {'summary': 'Done'},
              'final_response': 'Done',
              'reasoning': 'Done',
            });
          },
        ),
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
        onConfirmationRequired: (msg) {
          if (!confirmationShown.isCompleted) confirmationShown.complete(msg);
          return neverCompletes.future;
        },
      );

      final confirmSkill = CustomSkill(
        id: 'confirm_skill',
        name: 'Confirmed Send',
        description: 'Requires confirmation',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Tap Send',
            expectedElementHint: 'Send',
            actionTypeHint: SkillActionTypes.clickText,
            requiresConfirmation: true,
            confirmationMessage: 'Send message to Alice?',
          ),
        ],
      );

      final taskFuture = executor.executeTask(
        'Send message to Alice',
        sandboxSkill: confirmSkill,
        sandboxParameters: const {'target': 'Send'},
      );

      final promptMsg = await confirmationShown.future;
      expect(promptMsg, contains('Send message to Alice?'));
      executor.cancel();

      final outcome = await taskFuture.timeout(const Duration(seconds: 2));
      expect(outcome.toLowerCase(), contains('cancel'));
      expect(aiCalls, 0);

      // Verify confirmed step prompt is asked at most once even if step retries.
      var confirmCount = 0;
      var attempt = 0;
      installMockAccessibility(
        clickedTexts: clickedTexts,
        clickedCoords: clickedCoords,
        clickByTextResult: (_) {
          attempt++;
          return attempt >= 2; // Fail attempt 1 so step 0 repeats on turn 2.
        },
      );
      var retryAiCalls = 0;
      final retryExecutor = TaskExecutor(
        aiService: _StubAiService(
          taskResponder: (_, __) {
            retryAiCalls++;
            if (retryAiCalls <= 2) {
              return jsonEncode({
                'action': 'click_text',
                'params': {'text': 'Send'},
                'reasoning': 'Tap Send button',
              });
            }
            return jsonEncode({
              'action': 'done',
              'params': {'summary': 'Sent'},
              'final_response': 'Sent',
              'reasoning': 'Sent',
            });
          },
        ),
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
        onConfirmationRequired: (_) async {
          confirmCount++;
          return true;
        },
      );

      final retryResult = await retryExecutor.executeTask(
        'Send message to Alice',
        sandboxSkill: confirmSkill,
        sandboxParameters: const {'target': 'Send'},
      );
      expect(retryResult, contains('Sent'));
      expect(confirmCount, 1);
    });

    test('TaskQueueService.cancelCurrent and cancelAll immediately hide stop overlay before async teardown ends', () async {
      final overlayCalls = <({bool visible, String? label, int queuedCount})>[];
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => Duration.zero,
        stopOverlaySync: (visible, label, queuedCount) async {
          overlayCalls.add((
            visible: visible,
            label: label,
            queuedCount: queuedCount,
          ));
        },
      );

      final started1 = Completer<void>();
      final unblock1 = Completer<void>();
      final holdCleanup1 = Completer<void>();
      addTearDown(() {
        if (!unblock1.isCompleted) unblock1.complete();
        if (!holdCleanup1.isCompleted) holdCleanup1.complete();
      });

      final f1 = TaskQueueService().enqueue(
        title: 'Task With Slow Cleanup',
        source: QueuedTaskSource.homeChat,
        onCancel: () {
          if (!unblock1.isCompleted) unblock1.complete();
        },
        execute: () async {
          if (!started1.isCompleted) started1.complete();
          try {
            await unblock1.future;
          } finally {
            await holdCleanup1.future;
          }
          return 'cancelled_cleanly';
        },
      );
      await started1.future;

      overlayCalls.clear();
      TaskQueueService().cancelCurrent();
      await Future<void>.delayed(Duration.zero);

      expect(overlayCalls, isNotEmpty);
      expect(overlayCalls.last.visible, isFalse);
      expect(overlayCalls.last.label, isNull);
      expect(overlayCalls.last.queuedCount, 0);

      holdCleanup1.complete();
      await f1;

      // Also verify cancelAll() hides immediately while queued items existed.
      final started2 = Completer<void>();
      final unblock2 = Completer<void>();
      final holdCleanup2 = Completer<void>();
      addTearDown(() {
        if (!unblock2.isCompleted) unblock2.complete();
        if (!holdCleanup2.isCompleted) holdCleanup2.complete();
      });

      final f2 = TaskQueueService().enqueue(
        title: 'Active Task 2',
        source: QueuedTaskSource.homeChat,
        onCancel: () {
          if (!unblock2.isCompleted) unblock2.complete();
        },
        execute: () async {
          if (!started2.isCompleted) started2.complete();
          try {
            await unblock2.future;
          } finally {
            await holdCleanup2.future;
          }
          return 'cancelled_cleanly_2';
        },
      );
      await started2.future;
      final f3 = TaskQueueService().enqueue(
        title: 'Queued Task 3',
        source: QueuedTaskSource.telegram,
        execute: () async => 'never',
      );

      overlayCalls.clear();
      TaskQueueService().cancelAll();
      await Future<void>.delayed(Duration.zero);

      expect(overlayCalls, isNotEmpty);
      expect(overlayCalls.last.visible, isFalse);
      expect(overlayCalls.last.label, isNull);
      expect(overlayCalls.last.queuedCount, 0);

      holdCleanup2.complete();
      await f2;
      await f3;
    });
  });

  group('TaskHistoryScreen Queue Tab Widget Tests', () {
    testWidgets('shows live active and queued tasks and allows cancelling a queued item', (
      WidgetTester tester,
    ) async {
      final t1Started = Completer<void>();
      final t1Gate = Completer<void>();
      addTearDown(() {
        if (!t1Gate.isCompleted) t1Gate.complete();
      });

      final f1 = TaskQueueService().enqueue(
        title: 'Active Telegram Task',
        source: QueuedTaskSource.telegram,
        execute: () async {
          if (!t1Started.isCompleted) t1Started.complete();
          await t1Gate.future;
          return 'done_1';
        },
      );
      await t1Started.future;

      final f2 = TaskQueueService().enqueue(
        title: 'Pending Routine Task',
        source: QueuedTaskSource.routineScheduled,
        execute: () async => 'done_2',
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: TaskHistoryScreen(initialTabIndex: 1),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();

      expect(find.text('Active Telegram Task'), findsOneWidget);
      expect(find.text('Pending Routine Task'), findsOneWidget);
      expect(find.text('RUNNING'), findsOneWidget);
      expect(find.text('QUEUED'), findsOneWidget);

      await tester.tap(find.byTooltip('Cancel queued task'));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(await f2, 'Task cancelled by user.');
      expect(find.text('Pending Routine Task'), findsNothing);
      expect(find.text('Active Telegram Task'), findsOneWidget);

      t1Gate.complete();
      await tester.runAsync(() => f1);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('No active or queued tasks'), findsOneWidget);
    });
  });

  group('AgentRuntimeService Headless Initialization & UI Buffer', () {
    test('initializes shared singletons headlessly without UI and buffers Telegram UI messages', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.privateagent/accessibility'),
        (MethodCall call) async {
          switch (call.method) {
            case 'markDartReady':
            case 'startRoutineForegroundService':
            case 'stopRoutineForegroundService':
            case 'startBackgroundService':
            case 'scheduleRoutineAlarm':
            case 'cancelRoutineAlarm':
            case 'reloadTelegramPoller':
            case 'updateStopOverlay':
            case 'setTaskKeepAwake':
            case 'setKeepScreenOn':
            case 'setShowWhenLocked':
              return true;
            case 'consumePendingStop':
              return {'requested': false, 'clearQueue': false};
            case 'getPendingRoutines':
            case 'getPendingTelegramMessages':
            case 'getPendingTelegramCallbacks':
              return <dynamic>[];
            default:
              return true;
          }
        },
      );

      final runtime = AgentRuntimeService();
      await runtime.ensureInitialized();
      await runtime.ensureInitialized(); // idempotent

      expect(runtime.isInitialized, isTrue);
      expect(runtime.telegramService.onUiMessage, isNotNull);

      runtime.hasAttachedUiListener = false;
      runtime.telegramService.onUiMessage?.call('user', '📩 [Telegram] open whatsapp');
      final drained = runtime.takePendingUiMessages();
      expect(drained.length, 1);
      expect(drained.first.content, '📩 [Telegram] open whatsapp');
      expect(runtime.takePendingUiMessages(), isEmpty);
    });
  });

  group('HITL Suspend, Yield & WaitingTasks Queue Controls', () {
    test('awaitWhileYieldingScreen lets queued task run immediately while first task awaits reply, and /stop preserves waiting tasks unless /stop all', () async {
      final httpCalls = <_RecordedHttpCall>[];
      final telegram = TelegramService(
        ActionHandler(),
        _StubAiService(),
        clientFactory: () => _StubTelegramHttpClient(httpCalls),
      )..configureForTest(botToken: 'TEST_TOKEN', lastActiveChatId: 'chat_wait');
      addTearDown(telegram.dispose);

      TaskQueueService().configureForTest(
        startupDelayGenerator: () => Duration.zero,
      );
      HitlSettingsService().configureForTest();

      final taskAYielded = Completer<void>();
      final replyGate = Completer<HumanInputResponse>();
      final taskBGate = Completer<void>();
      final taskBStarted = Completer<void>();
      var taskBCancelled = false;
      var taskCCompletedBeforeReply = false;

      final futureA = TaskQueueService().enqueue(
        title: 'Submit OTP Form',
        source: QueuedTaskSource.telegram,
        execute: () async {
          final resp =
              await TaskQueueService().awaitWhileYieldingScreen<HumanInputResponse>(
            waitingReason: 'Waiting for Telegram reply',
            checkpointId: 'cp_otp_1',
            expiresAt: DateTime.now().add(const Duration(minutes: 10)),
            hitlQuestion: 'Enter 6-digit OTP',
            hitlOrigin: 'telegram',
            onYielded: () async {
              if (!taskAYielded.isCompleted) taskAYielded.complete();
            },
            waitFn: () => replyGate.future,
            onCancelledFallback: () =>
                HumanInputResponse.cancelled(channel: 'telegram'),
          );
          return resp.answered ? 'OTP=${resp.value}' : 'Cancelled';
        },
      );

      await taskAYielded.future;

      final futureB = TaskQueueService().enqueue(
        title: 'Quick Status Task',
        source: QueuedTaskSource.routineScheduled,
        onCancel: () {
          taskBCancelled = true;
          if (!taskBGate.isCompleted) taskBGate.complete();
        },
        execute: () async {
          if (!taskBStarted.isCompleted) taskBStarted.complete();
          await taskBGate.future;
          return 'B stopped';
        },
      );

      await taskBStarted.future;
      final midSnap = TaskQueueService().snapshotNotifier.value;
      expect(midSnap.waitingTasks.length, 1);
      expect(midSnap.waitingTasks.first.title, 'Submit OTP Form');
      expect(midSnap.activeTask?.title, 'Quick Status Task');
      expect(midSnap.hasAnyTasks, isTrue);

      // `/queue` shows both running and waiting sections
      await telegram.handleIncomingMessageForTest(
        'chat_wait',
        '/queue',
        messageId: 'q_wait_1',
      );
      final qText = httpCalls.last.body?['text']?.toString() ?? '';
      expect(
        qText,
        allOf(
          contains('Quick Status Task'),
          contains('Waiting for Human Input'),
          contains('Submit OTP Form'),
        ),
      );

      // Regular `/stop` stops Quick Status Task but keeps Submit OTP Form waiting
      await telegram.handleIncomingMessageForTest(
        'chat_wait',
        '/stop',
        messageId: 'q_stop_only_active',
      );
      await futureB;
      expect(TaskQueueService().waitingTasks.length, 1);
      expect(TaskQueueService().isBusy, isFalse);
      expect(TaskQueueService().hasAnyTasks, isTrue);

      // Enqueue Task C and complete it BEFORE Task A ever receives its reply
      final futureC = TaskQueueService().enqueue(
        title: 'Task C While Waiting',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          taskCCompletedBeforeReply = true;
          return 'C done';
        },
      );
      expect(await futureC, 'C done');
      expect(taskBCancelled, isTrue);
      expect(taskCCompletedBeforeReply, isTrue);

      // Now answer Task A and verify it reacquires the slot and completes
      replyGate.complete(
        HumanInputResponse.answeredValue('654321', channel: 'telegram'),
      );
      expect(await futureA, 'OTP=654321');
      expect(TaskQueueService().hasAnyTasks, isFalse);
    });

    testWidgets('Queue tab renders waiting tasks and supports cancelling waiting task', (
      WidgetTester tester,
    ) async {
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => Duration.zero,
      );
      final gate = Completer<HumanInputResponse>();
      var cancelHookCalled = false;

      final taskFuture = TaskQueueService().enqueue(
        title: 'Approve Wire Transfer',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          final resp =
              await TaskQueueService().awaitWhileYieldingScreen<HumanInputResponse>(
            waitingReason: 'Waiting for your reply',
            checkpointId: 'cp_ui_1',
            expiresAt: DateTime.now().add(const Duration(minutes: 10)),
            hitlQuestion: 'Approve sending \$50 to Alice?',
            hitlOrigin: 'in_app',
            onCancelWaiting: () {
              cancelHookCalled = true;
              if (!gate.isCompleted) {
                gate.complete(HumanInputResponse.cancelled(channel: 'in_app'));
              }
            },
            waitFn: () => gate.future,
            onCancelledFallback: () =>
                HumanInputResponse.cancelled(channel: 'in_app'),
          );
          return resp.cancelled ? 'Cancelled wait' : 'Done';
        },
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: TaskHistoryScreen(initialTabIndex: 1),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.text('WAITING REPLY'), findsOneWidget);
      expect(find.text('Approve Wire Transfer'), findsOneWidget);
      expect(find.textContaining('Approve sending \$50 to Alice?'), findsOneWidget);
      expect(find.text('Respond'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(cancelHookCalled, isTrue);
      expect(await tester.runAsync(() => taskFuture), 'Cancelled wait');
      await tester.pumpAndSettle();
      expect(find.text('No active or queued tasks'), findsOneWidget);
    });
  });

  group('TaskQueueService Routine Priority & Interactive Barriers (#30)', () {
    test('orders waiting automated routines by priorityRank and keeps interactive FIFO barriers intact', () async {
      final blockerStarted = Completer<void>();
      final blockerRelease = Completer<void>();
      final executionOrder = <String>[];
      final queuedPositions = <(String, int)>[];

      final blockerFuture = TaskQueueService().enqueue(
        title: 'Active Holder',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          executionOrder.add('blocker');
          blockerStarted.complete();
          await blockerRelease.future;
          return 'blocker done';
        },
      );
      await blockerStarted.future;

      // First automated segment before any queued interactive task
      final fAuto4 = TaskQueueService().enqueue(
        title: 'Auto #4',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r4',
        priorityRank: 3,
        onQueued: (pos) => queuedPositions.add(('auto4', pos)),
        execute: () async {
          executionOrder.add('auto4');
          return 'auto4';
        },
      );
      final fAuto2BeforeBarrier = TaskQueueService().enqueue(
        title: 'Auto #2 Before Barrier',
        source: QueuedTaskSource.routineScheduled,
        routineId: 'r2',
        priorityRank: 1,
        onQueued: (pos) => queuedPositions.add(('auto2', pos)),
        execute: () async {
          executionOrder.add('auto2');
          return 'auto2';
        },
      );

      // Interactive barriers (Chat, Telegram, Manual Routine, Overlay)
      final fChat = TaskQueueService().enqueue(
        title: 'Chat Barrier',
        source: QueuedTaskSource.homeChat,
        onQueued: (pos) => queuedPositions.add(('chat', pos)),
        execute: () async {
          executionOrder.add('chat');
          return 'chat';
        },
      );
      final fTelegram = TaskQueueService().enqueue(
        title: 'Telegram Barrier',
        source: QueuedTaskSource.telegram,
        execute: () async {
          executionOrder.add('telegram');
          return 'telegram';
        },
      );
      final fManual = TaskQueueService().enqueue(
        title: 'Manual Routine Barrier',
        source: QueuedTaskSource.routineManual,
        routineId: 'r4',
        execute: () async {
          executionOrder.add('manual');
          return 'manual';
        },
      );

      // Trailing automated segment behind interactive barriers
      final fAuto5 = TaskQueueService().enqueue(
        title: 'Auto #5',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r5',
        priorityRank: 4,
        execute: () async {
          executionOrder.add('auto5');
          return 'auto5';
        },
      );
      final fAuto1First = TaskQueueService().enqueue(
        title: 'Auto #1 (A)',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r1',
        priorityRank: 0,
        execute: () async {
          executionOrder.add('auto1_a');
          return 'auto1_a';
        },
      );
      final fAuto1Second = TaskQueueService().enqueue(
        title: 'Auto #1 (B allowStack)',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r1',
        priorityRank: 0,
        onQueued: (pos) => queuedPositions.add(('auto1_b', pos)),
        execute: () async {
          executionOrder.add('auto1_b');
          return 'auto1_b';
        },
      );

      expect(
        TaskQueueService().queuedTasks.map((t) => t.title).toList(),
        [
          'Auto #2 Before Barrier',
          'Auto #4',
          'Chat Barrier',
          'Telegram Barrier',
          'Manual Routine Barrier',
          'Auto #1 (A)',
          'Auto #1 (B allowStack)',
          'Auto #5',
        ],
      );
      expect(queuedPositions, [
        ('auto4', 2),
        ('auto2', 2),
        ('chat', 4),
        ('auto1_b', 8),
      ]);

      blockerRelease.complete();
      await Future.wait([
        blockerFuture,
        fAuto4,
        fAuto2BeforeBarrier,
        fChat,
        fTelegram,
        fManual,
        fAuto5,
        fAuto1First,
        fAuto1Second,
      ]);

      expect(executionOrder, [
        'blocker',
        'auto2',
        'auto4',
        'chat',
        'telegram',
        'manual',
        'auto1_a',
        'auto1_b',
        'auto5',
      ]);
    });

    test('idle startup delay allows higher-priority automated burst arrival without breaking interactive barriers', () async {
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => const Duration(milliseconds: 50),
      );
      final executionOrder = <String>[];

      final fAuto3 = TaskQueueService().enqueue(
        title: 'Auto #3 Arrives First',
        source: QueuedTaskSource.routineScheduled,
        routineId: 'r3',
        priorityRank: 2,
        execute: () async {
          executionOrder.add('auto3');
          return 'auto3';
        },
      );

      await Future.delayed(const Duration(milliseconds: 5));
      final fAuto1 = TaskQueueService().enqueue(
        title: 'Auto #1 Arrives Mid-Jitter',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r1',
        priorityRank: 0,
        execute: () async {
          executionOrder.add('auto1');
          return 'auto1';
        },
      );

      await Future.delayed(const Duration(milliseconds: 5));
      final fChatAfter = TaskQueueService().enqueue(
        title: 'Interactive Chat After Automated Burst',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          executionOrder.add('chat');
          return 'chat';
        },
      );

      await Future.wait([fAuto3, fAuto1, fChatAfter]);
      expect(executionOrder, ['auto1', 'auto3', 'chat']);
    });

    test('HITL _resumeQueue maintains priority ahead of unstarted higher-rank automated queue entries', () async {
      final hitlWaitGate = Completer<HumanInputResponse>();
      final hitlYielded = Completer<void>();
      final executionOrder = <String>[];

      final fSuspended = TaskQueueService().enqueue(
        title: 'Suspended Low Routine #4',
        source: QueuedTaskSource.routineScheduled,
        routineId: 'r4',
        priorityRank: 3,
        execute: () async {
          executionOrder.add('r4_start');
          final reply =
              await TaskQueueService().awaitWhileYieldingScreen<HumanInputResponse>(
            waitingReason: 'Waiting reply',
            checkpointId: 'cp_prio_1',
            waitFn: () => hitlWaitGate.future,
            onCancelledFallback: () => HumanInputResponse.cancelled(),
            onYielded: () async => hitlYielded.complete(),
          );
          executionOrder.add('r4_resumed:${reply.value}');
          return 'r4 done';
        },
      );

      await hitlYielded.future;

      final blockerStarted = Completer<void>();
      final blockerRelease = Completer<void>();
      final fBlocker = TaskQueueService().enqueue(
        title: 'Blocker Chat',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          executionOrder.add('blocker');
          blockerStarted.complete();
          await blockerRelease.future;
          return 'blocker';
        },
      );
      await blockerStarted.future;

      final fAuto1 = TaskQueueService().enqueue(
        title: 'High Routine #1',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r1',
        priorityRank: 0,
        execute: () async {
          executionOrder.add('r1');
          return 'r1';
        },
      );

      hitlWaitGate.complete(HumanInputResponse.answeredValue('OK'));
      await Future<void>.delayed(Duration.zero);
      blockerRelease.complete();

      await Future.wait([fSuspended, fBlocker, fAuto1]);
      expect(
        executionOrder,
        ['r4_start', 'blocker', 'r4_resumed:OK', 'r1'],
      );
    });

    test('RoutineService.reorderRoutines reprioritizes pending automated queue segments while respecting barriers', () async {
      RoutineService().configureForTest(
        initialRoutines: const [
          AutonomousRoutine(
            id: 'r1',
            name: 'Routine One',
            description: 'First',
            personaId: 'general_assistant',
            goalPrompt: 'One',
            successCriteria: 'Done',
          ),
          AutonomousRoutine(
            id: 'r2',
            name: 'Routine Two',
            description: 'Second',
            personaId: 'general_assistant',
            goalPrompt: 'Two',
            successCriteria: 'Done',
          ),
          AutonomousRoutine(
            id: 'r3',
            name: 'Routine Three',
            description: 'Third',
            personaId: 'general_assistant',
            goalPrompt: 'Three',
            successCriteria: 'Done',
          ),
        ],
        skipDiskIo: true,
      );

      final blockerStarted = Completer<void>();
      final blockerRelease = Completer<void>();
      final executionOrder = <String>[];

      final fBlocker = TaskQueueService().enqueue(
        title: 'Active Task',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          blockerStarted.complete();
          await blockerRelease.future;
          return 'active';
        },
      );
      await blockerStarted.future;

      final fR2Front = TaskQueueService().enqueue(
        title: 'Routine Two (Before Chat)',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r2',
        priorityRank: 1,
        execute: () async {
          executionOrder.add('r2_front');
          return 'r2_front';
        },
      );
      final fChatBarrier = TaskQueueService().enqueue(
        title: 'Mid Chat Barrier',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          executionOrder.add('chat');
          return 'chat';
        },
      );
      final fR1Tail = TaskQueueService().enqueue(
        title: 'Routine One (After Chat)',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r1',
        priorityRank: 0,
        execute: () async {
          executionOrder.add('r1_tail');
          return 'r1_tail';
        },
      );
      final fR3Tail = TaskQueueService().enqueue(
        title: 'Routine Three (After Chat)',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r3',
        priorityRank: 2,
        execute: () async {
          executionOrder.add('r3_tail');
          return 'r3_tail';
        },
      );

      // Reorder globally so r3 > r2 > r1
      await RoutineService().reorderRoutines(['r3', 'r2', 'r1']);

      expect(
        TaskQueueService().queuedTasks.map((e) => e.title).toList(),
        [
          'Routine Two (Before Chat)',
          'Mid Chat Barrier',
          'Routine Three (After Chat)',
          'Routine One (After Chat)',
        ],
      );
      expect(TaskQueueService().queuedTasks[2].priorityRank, 0);
      expect(TaskQueueService().queuedTasks[3].priorityRank, 2);

      blockerRelease.complete();
      await Future.wait([fBlocker, fR2Front, fChatBarrier, fR1Tail, fR3Tail]);
      expect(executionOrder, ['r2_front', 'chat', 'r3_tail', 'r1_tail']);
    });

    testWidgets('Queue tab displays Seq #N priority badge on queued automated routine cards', (
      WidgetTester tester,
    ) async {
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => Duration.zero,
      );
      final blockerStarted = Completer<void>();
      final blockerRelease = Completer<void>();

      final fActive = TaskQueueService().enqueue(
        title: 'Interactive Task',
        source: QueuedTaskSource.homeChat,
        execute: () async {
          blockerStarted.complete();
          await blockerRelease.future;
          return 'done';
        },
      );
      await blockerStarted.future;

      final fAuto = TaskQueueService().enqueue(
        title: 'Priority Routine Alpha',
        source: QueuedTaskSource.externalTrigger,
        routineId: 'r_alpha',
        priorityRank: 2,
        execute: () async => 'done',
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: TaskHistoryScreen(initialTabIndex: 1),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Priority Routine Alpha'), findsOneWidget);
      expect(find.text('Seq #3'), findsOneWidget);

      blockerRelease.complete();
      await tester.runAsync(() => Future.wait([fActive, fAuto]));
      await tester.pumpAndSettle();
    });
  });
}
