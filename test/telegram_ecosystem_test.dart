import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_action.dart';
import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/agent_tool.dart';
import 'package:private_agent/models/autonomous_routine.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/hitl_request.dart';
import 'package:private_agent/services/action_handler.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/device_tools_service.dart';
import 'package:private_agent/services/hardware_settings_service.dart';
import 'package:private_agent/services/hitl_settings_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_router_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_scheduler_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/shizuku_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/services/task_queue_service.dart';
import 'package:private_agent/services/telegram_service.dart';

class _RecordedTelegramCall {
  final String method;
  final String endpoint;
  final Map<String, dynamic>? jsonBody;
  final Map<String, String> fields;
  final Map<String, int> fileSizes;

  _RecordedTelegramCall({
    required this.method,
    required this.endpoint,
    this.jsonBody,
    this.fields = const {},
    this.fileSizes = const {},
  });
}

class _FakeTelegramHttpClient extends http.BaseClient {
  final List<_RecordedTelegramCall> calls;
  final int Function()? nextMessageId;
  int _nextMessageId = 500;
  int failSendMessageCount = 0;
  int failStatusCode = 500;

  _FakeTelegramHttpClient(this.calls, {this.nextMessageId});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final endpoint = request.url.pathSegments.isNotEmpty
        ? request.url.pathSegments.last
        : request.url.path;

    if (request is http.MultipartRequest) {
      final sizes = <String, int>{};
      for (final file in request.files) {
        sizes[file.field] = file.length;
      }
      calls.add(
        _RecordedTelegramCall(
          method: request.method,
          endpoint: endpoint,
          fields: Map<String, String>.from(request.fields),
          fileSizes: sizes,
        ),
      );
    } else if (request is http.Request) {
      Map<String, dynamic>? decoded;
      if (request.body.trim().isNotEmpty) {
        final raw = jsonDecode(request.body);
        if (raw is Map<String, dynamic>) {
          decoded = raw;
        }
      }
      calls.add(
        _RecordedTelegramCall(
          method: request.method,
          endpoint: endpoint,
          jsonBody: decoded,
        ),
      );
    }

    final msgId = nextMessageId != null ? nextMessageId!() : ++_nextMessageId;
    if (endpoint == 'sendMessage' && failSendMessageCount > 0) {
      failSendMessageCount--;
      return http.StreamedResponse(
        Stream<List<int>>.value(
          utf8.encode(jsonEncode({'ok': false, 'description': 'transient'})),
        ),
        failStatusCode,
        headers: {'content-type': 'application/json'},
      );
    }
    final payload = jsonEncode({
      'ok': true,
      'result': {'message_id': msgId},
    });
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(payload)),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

class _FakeEcosystemAiService extends AiService {
  final bool configured;
  final String Function(String systemPrompt, String prompt)? taskResponder;
  final String Function({
    required String message,
    String? systemPromptAppendix,
    String? memoryContext,
    String? ecosystemContext,
    List<Map<String, String>>? historyOverride,
  })? chatResponder;

  int taskCallCount = 0;
  int chatCallCount = 0;
  final List<String> recordedTaskPrompts = [];
  final List<String?> recordedSystemAppendices = [];
  final List<String?> recordedEcosystemContexts = [];
  final List<List<Map<String, String>>?> recordedHistoryOverrides = [];

  _FakeEcosystemAiService({
    this.configured = true,
    this.taskResponder,
    this.chatResponder,
  });

  @override
  bool get isConfigured => configured;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    taskCallCount++;
    recordedTaskPrompts.add(prompt);
    final text = taskResponder != null
        ? taskResponder!(systemPrompt, prompt)
        : '{}';
    return AiResponse(text, 120);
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
    chatCallCount++;
    recordedSystemAppendices.add(systemPromptAppendix);
    recordedEcosystemContexts.add(ecosystemContext);
    recordedHistoryOverrides.add(historyOverride);

    if (historyOverride != null) {
      historyOverride.add({'role': 'user', 'content': message});
    }
    final reply = chatResponder != null
        ? chatResponder!(
            message: message,
            systemPromptAppendix: systemPromptAppendix,
            memoryContext: memoryContext,
            ecosystemContext: ecosystemContext,
            historyOverride: historyOverride,
          )
        : 'Reply to: $message';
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
  late File sampleMediaFile;
  late List<AgentPersona> testPersonas;
  late List<CustomSkill> testSkills;
  late List<AutonomousRoutine> testRoutines;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('telegram_ecosystem_test_');
    sampleMediaFile = File('${tempDir.path}/vacation_sunset.jpg');
    await sampleMediaFile.writeAsBytes([255, 216, 255, 224, 1, 2, 3, 4]);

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
        case 'isBackgroundServiceRunning':
        case 'isScreenInteractive':
        case 'reloadTelegramPoller':
        case 'setKeepScreenOn':
        case 'startExecutionMode':
        case 'stopExecutionMode':
        case 'setTaskKeepAwake':
        case 'setShowWhenLocked':
        case 'wakeScreen':
        case 'dismissKeyguard':
        case 'showToast':
        case 'pressHome':
          return true;
        case 'isKeyguardLocked':
          return false;
        case 'takeScreenshot':
          return base64Encode([137, 80, 78, 71, 13, 10, 26, 10]);
        case 'getCurrentPackage':
          return 'com.whatsapp';
        case 'dumpScreen':
          return [
            {
              'text': 'Alice: Lunch at 1pm tomorrow?',
              'contentDescription': '',
              'className': 'android.widget.TextView',
              'isClickable': false,
              'isEditable': false,
              'isScrollable': false,
              'bounds': {'left': 0, 'top': 100, 'right': 800, 'bottom': 250},
              'index': 0,
              'depth': 1,
            },
          ];
        case 'queryDeviceMedia':
          return [
            {
              'uri': 'content://media/external/images/media/42',
              'name': 'vacation_sunset.jpg',
              'mediaType': 'photo',
              'mimeType': 'image/jpeg',
              'size': 8,
            },
          ];
        case 'copyMediaToCache':
          return sampleMediaFile.path;
        case 'getPendingTelegramMessages':
        case 'getPendingTelegramCallbacks':
          return <Map<String, String>>[];
        default:
          return null;
      }
    });

    testSkills = [
      CustomSkill(
        id: 'skill_social',
        name: 'Instagram Poster',
        description: 'Publishes photos and reels with captions',
        category: 'Social',
        triggerKeywords: ['instagram', 'post', 'caption', 'reel'],
      ),
      CustomSkill(
        id: 'skill_finance',
        name: 'Expense Logger',
        description: 'Logs invoices, receipts, and daily spending',
        category: 'Finance',
        triggerKeywords: ['expense', 'invoice', 'budget', 'receipt'],
      ),
    ];

    testPersonas = [
      AgentPersona(
        id: 'general_assistant',
        name: 'General Assistant',
        description: 'Balanced everyday helper for general queries and actions',
        systemPromptModifier: 'Be concise and helpful.',
        isDefault: true,
      ),
      AgentPersona(
        id: 'social_manager',
        name: 'Social Media Manager',
        description: 'Handles Instagram posts, captions, and social sharing',
        systemPromptModifier: 'Write engaging captions for social posts.',
        assignedSkillIds: ['skill_social'],
      ),
      AgentPersona(
        id: 'finance_tracker',
        name: 'Finance Tracker',
        description: 'Manages expenses, budgets, and invoice calculations',
        systemPromptModifier: 'Audit financial figures carefully.',
        assignedSkillIds: ['skill_finance'],
      ),
    ];

    testRoutines = [
      const AutonomousRoutine(
        id: 'routine_morning_brief',
        name: 'Morning Summary',
        description: 'Summarizes unread chats and calendar alerts every morning',
        personaId: 'general_assistant',
        goalPrompt: 'Check unread notifications and summarize urgent items.',
        successCriteria: 'Summary posted.',
        isEnabled: true,
      ),
    ];

    CustomSkillService().configureForTest(
      initialSkills: testSkills,
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    PersonaService().configureForTest(
      initialPersonas: testPersonas,
      activePersonaId: 'general_assistant',
      isAutoPersonaMode: true,
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    RoutineService().configureForTest(
      initialRoutines: testRoutines,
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
    TelegramService.resetRoutineNotificationsForTest();
  });

  tearDown(() async {
    TelegramService.resetRoutineNotificationsForTest();
    RoutineSchedulerService().resetTriggerStateForTest();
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

  group('PersonaService Auto/Pin Mode & Lookup', () {
    test('defaults to Auto mode with fallback to isDefault persona', () async {
      final svc = PersonaService();
      expect(svc.isAutoPersonaMode, isTrue);
      expect(svc.getDefaultFallbackPersona().id, 'general_assistant');
      expect(svc.getActivePersona().id, 'general_assistant');

      final notifierEvents = <bool>[];
      svc.autoPersonaModeNotifier.addListener(() {
        notifierEvents.add(svc.autoPersonaModeNotifier.value);
      });

      await svc.pinPersona('finance_tracker');
      expect(svc.isAutoPersonaMode, isFalse);
      expect(svc.getActivePersona().id, 'finance_tracker');
      expect(notifierEvents, [false]);

      await svc.setAutoPersonaMode(true);
      expect(svc.isAutoPersonaMode, isTrue);
      expect(svc.getActivePersona().id, 'general_assistant');
      expect(notifierEvents, [false, true]);
    });

    test('findPersonaByQuery resolves exact, partial, and id matches', () {
      final svc = PersonaService();
      expect(svc.findPersonaByQuery('Social Media Manager')?.id, 'social_manager');
      expect(svc.findPersonaByQuery('social')?.id, 'social_manager');
      expect(svc.findPersonaByQuery('finance_tracker')?.id, 'finance_tracker');
      expect(svc.findPersonaByQuery('nonexistent'), isNull);
    });
  });

  group('PersonaRouterService Ecosystem Determination', () {
    test('extracts @Persona and phrase overrides without LLM call', () async {
      final fakeAi = _FakeEcosystemAiService();
      final router = PersonaRouterService(fakeAi);

      final mentionDecision = await router.resolveRequest(
        '@Social Media Manager schedule sunset photo',
      );
      expect(mentionDecision.persona.id, 'social_manager');
      expect(mentionDecision.wasAutoSelected, isFalse);
      expect(mentionDecision.effectiveQuery, 'schedule sunset photo');
      expect(fakeAi.taskCallCount, 0);

      final phraseDecision = await router.resolveRequest(
        'using Finance Tracker: log \$42 coffee receipt',
      );
      expect(phraseDecision.persona.id, 'finance_tracker');
      expect(phraseDecision.wasAutoSelected, isFalse);
      expect(phraseDecision.effectiveQuery, 'log \$42 coffee receipt');
      expect(fakeAi.taskCallCount, 0);
    });

    test('respects pinned persona mode and fast-paths trivial greetings', () async {
      final fakeAi = _FakeEcosystemAiService();
      final router = PersonaRouterService(fakeAi);

      // Trivial greeting fast-paths in Auto mode
      final greeting = await router.resolveRequest('hello there!');
      expect(greeting.persona.id, 'general_assistant');
      expect(greeting.isTrivialChat, isTrue);
      expect(greeting.intentType, EcosystemIntentType.chat);
      expect(fakeAi.taskCallCount, 0);

      // Pinned mode overrides Auto determination
      await PersonaService().pinPersona('finance_tracker');
      final pinned = await router.resolveRequest('check unread social comments');
      expect(pinned.persona.id, 'finance_tracker');
      expect(pinned.wasAutoSelected, isFalse);
      expect(fakeAi.taskCallCount, 0);
    });

    test('routes via LLM JSON catalog and parses routine/media intents', () async {
      final fakeAi = _FakeEcosystemAiService(
        taskResponder: (sys, prompt) => jsonEncode({
          'persona_id': 'social_manager',
          'confidence': 0.92,
          'intent_type': 'skill_or_task',
          'matched_routine_id': null,
          'routine_action': null,
          'rationale': 'Matches Social Media Manager Instagram skills.',
        }),
      );
      final router = PersonaRouterService(fakeAi);

      final decision = await router.resolveRequest(
        'Post my sunset photo with an engaging caption',
      );
      expect(decision.persona.id, 'social_manager');
      expect(decision.wasAutoSelected, isTrue);
      expect(decision.confidence, closeTo(0.92, 0.001));
      expect(decision.intentType, EcosystemIntentType.skillOrTask);
      expect(fakeAi.taskCallCount, 1);

      // Routine match via LLM
      final routineAi = _FakeEcosystemAiService(
        taskResponder: (sys, prompt) => jsonEncode({
          'persona_id': 'general_assistant',
          'confidence': 0.96,
          'intent_type': 'routine',
          'matched_routine_id': 'routine_morning_brief',
          'routine_action': 'enable',
          'rationale': 'User wants to enable Morning Summary routine.',
        }),
      );
      final routineDecision = await PersonaRouterService(
        routineAi,
      ).resolveRequest('enable my morning summary routine');
      expect(routineDecision.intentType, EcosystemIntentType.routine);
      expect(routineDecision.matchedRoutineId, 'routine_morning_brief');
      expect(routineDecision.routineAction, 'enable');
    });

    test('falls back deterministically when offline or LLM JSON fails', () async {
      final offlineAi = _FakeEcosystemAiService(configured: false);
      final router = PersonaRouterService(offlineAi);

      final fin = await router.resolveRequest(
        'Please log my lunch expense invoice and budget total',
      );
      expect(fin.persona.id, 'finance_tracker');
      expect(fin.wasAutoSelected, isTrue);

      final malformedAi = _FakeEcosystemAiService(
        configured: true,
        taskResponder: (_, __) => 'not valid json response',
      );
      final mediaDecision = await PersonaRouterService(
        malformedAi,
      ).resolveRequest('send photo from camera gallery');
      expect(mediaDecision.intentType, EcosystemIntentType.mediaShare);
    });
  });

  group('TelegramService Chunking & Multipart Uploads', () {
    test('chunkMessage preserves text while keeping every chunk <= 4096 chars', () {
      const shortText = 'Quick reply from assistant';
      expect(TelegramService.chunkMessage(shortText), [shortText]);
      expect(TelegramService.chunkMessage('   '), isEmpty);

      final para = List.filled(250, 'Paragraph line with words.').join(' ');
      final longText = '$para\n\n$para\n\n$para';
      final chunks = TelegramService.chunkMessage(longText);
      expect(chunks.length, greaterThan(1));
      for (final chunk in chunks) {
        expect(chunk.length, lessThanOrEqualTo(TelegramService.maxMessageChars));
      }
      expect(chunks.join('\n').replaceAll(RegExp(r'\s+'), ' '),
          longText.replaceAll(RegExp(r'\s+'), ' '));
    });

    test('sendPhotoBytes and sendMediaFile enforce 50MB cap and route multipart endpoints', () async {
      final recordedCalls = <_RecordedTelegramCall>[];
      final telegram = TelegramService(
        ActionHandler(),
        _FakeEcosystemAiService(),
        clientFactory: () => _FakeTelegramHttpClient(recordedCalls),
      )..configureForTest(botToken: 'TEST_TOKEN', lastActiveChatId: 'chat_1');

      // 1. Oversized photo payload rejected before network upload
      final oversized = Uint8List(TelegramService.maxUploadBytes + 1);
      final tooLargeOk = await telegram.sendPhotoBytes('chat_1', oversized);
      expect(tooLargeOk, isFalse);
      expect(
        recordedCalls.any((c) => c.endpoint == 'sendPhoto'),
        isFalse,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              (c.jsonBody?['text']?.toString().contains('50MB') ?? false),
        ),
        isTrue,
      );

      recordedCalls.clear();

      // 2. Valid screenshot bytes upload via sendPhoto
      final photoOk = await telegram.sendPhotoBytes(
        'chat_1',
        Uint8List.fromList([1, 2, 3, 4]),
        caption: 'Screen view',
      );
      expect(photoOk, isTrue);
      expect(recordedCalls.last.endpoint, 'sendPhoto');
      expect(recordedCalls.last.fields['chat_id'], 'chat_1');
      expect(recordedCalls.last.fields['caption'], 'Screen view');
      expect(recordedCalls.last.fileSizes['photo'], 4);

      // 3. sendMediaFile routes video -> sendVideo and cleans up temp file when deleteAfterSend=true
      final tempVideo = File('${tempDir.path}/clip.mp4');
      await tempVideo.writeAsBytes([10, 20, 30, 40, 50]);
      final videoOk = await telegram.sendMediaFile(
        'chat_1',
        tempVideo.path,
        mediaType: 'video',
        caption: 'Clip',
        deleteAfterSend: true,
      );
      expect(videoOk, isTrue);
      expect(recordedCalls.last.endpoint, 'sendVideo');
      expect(recordedCalls.last.fileSizes['video'], 5);
      expect(await tempVideo.exists(), isFalse);
    });
  });

  group('TelegramService Ecosystem Commands, Confirmations, Timeouts & Busy Guard', () {
    test('slash commands list ecosystem items and toggle persona mode', () async {
      final recordedCalls = <_RecordedTelegramCall>[];
      final telegram = TelegramService(
        ActionHandler(),
        _FakeEcosystemAiService(),
        clientFactory: () => _FakeTelegramHttpClient(recordedCalls),
      )..configureForTest(botToken: 'TEST_TOKEN');

      await telegram.handleIncomingMessageForTest('c1', '/help', messageId: 'm1');
      expect(
        recordedCalls.last.jsonBody?['text']?.toString(),
        allOf(contains('/personas'), contains('/routines'), contains('/screenshot')),
      );

      await telegram.handleIncomingMessageForTest('c1', '/personas', messageId: 'm2');
      final personasMsg = recordedCalls.last.jsonBody!;
      expect(personasMsg['text'].toString(), contains('Social Media Manager'));
      expect(personasMsg['reply_markup']?['inline_keyboard'], isNotNull);

      await telegram.handleIncomingMessageForTest(
        'c1',
        '/persona Finance Tracker',
        messageId: 'm3',
      );
      expect(PersonaService().isAutoPersonaMode, isFalse);
      expect(PersonaService().getActivePersona().id, 'finance_tracker');

      await telegram.handleIncomingMessageForTest('c1', '/persona auto', messageId: 'm4');
      expect(PersonaService().isAutoPersonaMode, isTrue);

      await telegram.handleIncomingMessageForTest('c1', '/skills', messageId: 'm5');
      expect(recordedCalls.last.jsonBody?['text'].toString(), contains('Instagram Poster'));

      await telegram.handleIncomingMessageForTest('c1', '/routines', messageId: 'm6');
      expect(recordedCalls.last.jsonBody?['text'].toString(), contains('Morning Summary'));

      await telegram.handleIncomingMessageForTest('c1', '/status', messageId: 'm7');
      expect(recordedCalls.last.jsonBody?['text'].toString(), contains('Auto-Select'));
    });

    test('auto-selected task prompts Inline Keyboard and executes confirmed persona with isolated history', () async {
      final recordedCalls = <_RecordedTelegramCall>[];
      final fakeAi = _FakeEcosystemAiService(
        taskResponder: (sys, prompt) => jsonEncode({
          'persona_id': 'social_manager',
          'confidence': 0.9,
          'intent_type': 'chat',
          'matched_routine_id': null,
          'routine_action': null,
          'rationale': 'Social caption request.',
        }),
        chatResponder: ({
          required message,
          systemPromptAppendix,
          memoryContext,
          ecosystemContext,
          historyOverride,
        }) => 'Caption ready for $message!',
      );
      final telegram = TelegramService(
        ActionHandler(),
        fakeAi,
        clientFactory: () => _FakeTelegramHttpClient(recordedCalls),
        confirmationTimeout: const Duration(seconds: 2),
      )..configureForTest(botToken: 'TEST_TOKEN');

      // Start incoming auto-routed request asynchronously so it awaits callback confirmation
      final future = telegram.handleIncomingMessageForTest(
        'chat_42',
        'Write an Instagram caption for my sunset pic',
        messageId: 'msg_auto_1',
      );

      // Wait until the inline keyboard prompt is posted
      for (int i = 0;
          i < 100 &&
              !recordedCalls.any(
                (c) =>
                    c.endpoint == 'sendMessage' &&
                    c.jsonBody?['reply_markup'] != null,
              );
          i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }

      final promptCall = recordedCalls.lastWhere(
        (c) => c.endpoint == 'sendMessage' && c.jsonBody?['reply_markup'] != null,
      );
      final keyboard = promptCall.jsonBody!['reply_markup']['inline_keyboard'] as List;
      for (final row in keyboard) {
        for (final btn in (row as List)) {
          final cbData = btn['callback_data'] as String;
          expect(utf8.encode(cbData).length, lessThanOrEqualTo(64));
        }
      }
      final confirmCallbackData =
          (keyboard.first as List).first['callback_data'] as String;
      expect(confirmCallbackData, startsWith('pc:'));
      expect(confirmCallbackData, endsWith(':0'));

      // User taps Confirm button
      await telegram.handleIncomingCallbackForTest(
        'cb_1',
        'chat_42',
        '501',
        confirmCallbackData,
      );
      await future;

      expect(fakeAi.chatCallCount, 1);
      expect(
        fakeAi.recordedSystemAppendices.first,
        contains('engaging captions'),
      );
      expect(
        fakeAi.recordedEcosystemContexts.first,
        contains('Instagram Poster'),
      );
      expect(telegram.telegramHistory.length, 2);
      expect(fakeAi.recordedHistoryOverrides.single, isNotNull);
      expect(
        fakeAi.recordedHistoryOverrides.single!.length,
        telegram.telegramHistory.length,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              c.jsonBody!['text'].toString().contains('Social Media Manager') &&
              c.jsonBody!['text'].toString().contains('Caption ready'),
        ),
        isTrue,
      );
    });

    test('picking alternate persona button with long custom ID stays <= 64 bytes and overrides persona', () async {
      final longCustom = AgentPersona(
        id: 'persona_custom_very_long_identifier_exceeding_sixty_four_bytes_limit_check',
        name: 'Research_Analyst_Pro',
        description: 'Deep web and document analysis helper',
        systemPromptModifier: 'Cite evidence concisely.',
      );
      PersonaService().configureForTest(
        initialPersonas: [...testPersonas, longCustom],
        activePersonaId: 'general_assistant',
        isAutoPersonaMode: true,
        directoryProvider: () async => tempDir,
        skipDiskIo: true,
      );

      final recordedCalls = <_RecordedTelegramCall>[];
      final fakeAi = _FakeEcosystemAiService(
        taskResponder: (sys, prompt) => jsonEncode({
          'persona_id': 'social_manager',
          'confidence': 0.85,
          'intent_type': 'chat',
          'rationale': 'Initial suggestion.',
        }),
        chatResponder: ({
          required message,
          systemPromptAppendix,
          memoryContext,
          ecosystemContext,
          historyOverride,
        }) => 'Researched answer for $message',
      );
      final telegram = TelegramService(
        ActionHandler(),
        fakeAi,
        clientFactory: () => _FakeTelegramHttpClient(recordedCalls),
        confirmationTimeout: const Duration(seconds: 2),
      )..configureForTest(botToken: 'TEST_TOKEN');

      final future = telegram.handleIncomingMessageForTest(
        'chat_long',
        'Analyze this quarterly market report',
        messageId: 'msg_long_1',
      );

      for (int i = 0;
          i < 100 &&
              !recordedCalls.any(
                (c) =>
                    c.endpoint == 'sendMessage' &&
                    c.jsonBody?['reply_markup'] != null,
              );
          i++) {
        await Future.delayed(const Duration(milliseconds: 10));
      }

      final promptCall = recordedCalls.lastWhere(
        (c) => c.endpoint == 'sendMessage' && c.jsonBody?['reply_markup'] != null,
      );
      final keyboard = promptCall.jsonBody!['reply_markup']['inline_keyboard'] as List;
      String? customPickCallback;
      for (final row in keyboard) {
        for (final btn in (row as List)) {
          final cbData = btn['callback_data'] as String;
          expect(utf8.encode(cbData).length, lessThanOrEqualTo(64));
          if ((btn['text'] as String).contains('Research_Analyst_Pro')) {
            customPickCallback = cbData;
          }
        }
      }
      expect(customPickCallback, isNotNull);
      expect(customPickCallback, startsWith('pp:'));

      await telegram.handleIncomingCallbackForTest(
        'cb_long_1',
        'chat_long',
        '502',
        customPickCallback!,
      );
      await future;

      expect(fakeAi.chatCallCount, 1);
      expect(fakeAi.recordedSystemAppendices.single, contains('Cite evidence concisely'));
      expect(
        recordedCalls.any(
          (c) =>
              c.endpoint == 'editMessageText' &&
              c.jsonBody!['text'].toString().contains('Research_Analyst_Pro'),
        ),
        isTrue,
      );
      expect(
        recordedCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              c.jsonBody!['text'].toString().contains('Research_Analyst_Pro') &&
              c.jsonBody!['text'].toString().contains('Researched answer'),
        ),
        isTrue,
      );
    });

    test('confirmation timeout cancels safely by default and auto-proceeds when enabled', () async {
      final cancelCalls = <_RecordedTelegramCall>[];
      final cancelAi = _FakeEcosystemAiService(
        taskResponder: (sys, prompt) => jsonEncode({
          'persona_id': 'finance_tracker',
          'confidence': 0.88,
          'intent_type': 'chat',
          'rationale': 'Finance query.',
        }),
      );
      final cancelTelegram = TelegramService(
        ActionHandler(),
        cancelAi,
        clientFactory: () => _FakeTelegramHttpClient(cancelCalls),
        confirmationTimeout: const Duration(milliseconds: 40),
      )..configureForTest(
          botToken: 'TEST_TOKEN',
          autoProceedOnTimeout: false,
        );

      await cancelTelegram.handleIncomingMessageForTest(
        'chat_t1',
        'Audit my monthly expenses',
        messageId: 'msg_t1',
      );
      expect(cancelAi.chatCallCount, 0);
      expect(
        cancelCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              c.jsonBody!['text'].toString().contains('cancelled safely'),
        ),
        isTrue,
      );

      // Now enable autoProceedOnTimeout
      final proceedCalls = <_RecordedTelegramCall>[];
      final proceedAi = _FakeEcosystemAiService(
        taskResponder: (sys, prompt) => jsonEncode({
          'persona_id': 'finance_tracker',
          'confidence': 0.88,
          'intent_type': 'chat',
          'rationale': 'Finance query.',
        }),
        chatResponder: ({
          required message,
          systemPromptAppendix,
          memoryContext,
          ecosystemContext,
          historyOverride,
        }) => 'Monthly total looks balanced.',
      );
      final proceedTelegram = TelegramService(
        ActionHandler(),
        proceedAi,
        clientFactory: () => _FakeTelegramHttpClient(proceedCalls),
        confirmationTimeout: const Duration(milliseconds: 40),
      )..configureForTest(
          botToken: 'TEST_TOKEN',
          autoProceedOnTimeout: true,
        );

      await proceedTelegram.handleIncomingMessageForTest(
        'chat_t2',
        'Audit my monthly expenses',
        messageId: 'msg_t2',
      );
      expect(proceedAi.chatCallCount, 1);
      expect(
        proceedCalls.any(
          (c) =>
              c.endpoint == 'sendMessage' &&
              c.jsonBody!['text'].toString().contains('Monthly total looks balanced'),
        ),
        isTrue,
      );
    });

    test('busy guard rejects overlapping requests and /stop resets state', () async {
      final recordedCalls = <_RecordedTelegramCall>[];
      final telegram = TelegramService(
        ActionHandler(),
        _FakeEcosystemAiService(),
        clientFactory: () => _FakeTelegramHttpClient(recordedCalls),
      )..configureForTest(
          botToken: 'TEST_TOKEN',
          isExecutingCommand: true,
        );

      expect(telegram.isBusy, isTrue);
      await telegram.handleIncomingMessageForTest(
        'chat_busy',
        'Check my emails',
        messageId: 'msg_busy_1',
      );
      expect(
        recordedCalls.last.jsonBody?['text'].toString(),
        allOf(contains('currently running'), contains('/stop')),
      );

      await telegram.handleIncomingMessageForTest(
        'chat_busy',
        '/stop',
        messageId: 'msg_busy_stop',
      );
      expect(telegram.isBusy, isFalse);
      expect(
        recordedCalls.last.jsonBody?['text'].toString(),
        contains('Emergency stop sent'),
      );
    });
  });

  group('ActionHandler Media & TaskExecutor Scoped Skills / final_response', () {
    test('ActionHandler take_screenshot and send_media return rich metadata', () async {
      final handler = ActionHandler();

      final shotResult = await handler.execute(
        AgentAction(
          action: 'take_screenshot',
          params: const {},
          response: 'Taking screenshot',
        ),
      );
      expect(shotResult.success, isTrue);
      expect(shotResult.metadata?['media_type'], 'screenshot');
      expect(shotResult.metadata?['base64'], isNotEmpty);

      final mediaResult = await handler.execute(
        AgentAction(
          action: 'send_media',
          params: const {'media_type': 'photo', 'query': 'vacation'},
          response: 'Sending photo',
        ),
      );
      expect(mediaResult.success, isTrue);
      expect(mediaResult.metadata?['media_type'], 'photo');
      expect(mediaResult.metadata?['file_name'], 'vacation_sunset.jpg');
      expect(mediaResult.metadata?['file_path'], sampleMediaFile.path);
    });

    test('TaskExecutor scopes skills to overridePersona and extracts final_response', () async {
      final fakeAi = _FakeEcosystemAiService(
        taskResponder: (sys, prompt) {
          if (sys.contains('task intent router')) {
            // Confirm only social_manager's scoped skill was offered, never finance
            expect(prompt, contains('Instagram Poster'));
            expect(prompt, isNot(contains('Expense Logger')));
            return jsonEncode({'matched_skill_id': null, 'confidence': 0.0});
          }
          return jsonEncode({
            'action': 'done',
            'params': {},
            'reasoning': 'Found unread WhatsApp message on screen.',
            'is_complete': true,
            'final_response':
                'Alice asked: "Lunch at 1pm tomorrow?" in WhatsApp.',
          });
        },
      );

      final executor = TaskExecutor(
        aiService: fakeAi,
        screenService: ScreenAutomationService(),
        appLauncher: AppLauncherService(),
        shizukuService: ShizukuService(),
      );

      final socialPersona = PersonaService().getPersonaById('social_manager')!;
      final result = await executor.executeTask(
        'Check latest social update',
        overridePersona: socialPersona,
      );

      expect(result, 'Alice asked: "Lunch at 1pm tomorrow?" in WhatsApp.');
    });
  });

  group('Routine Telegram Notifications & Granularity Levels', () {
    test(
      'notifyRoutineActivity reloads SharedPreferences for native-saved chatId and retries transient 500',
      () async {
        SharedPreferences.setMockInitialValues({
          'telegram_enabled': true,
          'telegram_bot_token': 'NATIVE_SYNC_TOKEN',
        });
        final stalePrefs = await SharedPreferences.getInstance();
        expect(stalePrefs.getString('telegram_last_chat_id'), isNull);

        // Simulate native Kotlin writing chat ID directly to storage while Dart holds cached prefs
        SharedPreferences.setMockInitialValues({
          'telegram_enabled': true,
          'telegram_bot_token': 'NATIVE_SYNC_TOKEN',
          'telegram_last_chat_id': '99887766',
        });

        final calls = <_RecordedTelegramCall>[];
        final fakeClient = _FakeTelegramHttpClient(calls)
          ..failSendMessageCount = 1;
        TelegramService.routineNotifyRetryDelay = Duration.zero;
        TelegramService.routineNotifyClientFactoryForTest = () => fakeClient;

        await TelegramService.notifyRoutineActivity(
          routineName: 'Morning Digest',
          event: 'triggered',
          notifyLevel: RoutineTelegramNotifyLevel.basic,
          goalPrompt: 'Summarize unread notifications',
          triggerType: 'new_notification',
        );

        expect(calls.length, 2);
        expect(calls.first.endpoint, 'sendMessage');
        expect(calls.last.jsonBody?['chat_id'], '99887766');
        expect(
          calls.last.jsonBody?['text'].toString(),
          allOf(contains('Triggered'), contains('Morning Digest')),
        );
      },
    );

    test(
      'shouldEmitProgressForLevel and notifyRoutineProgress enforce off/basic/important/detailed filtering',
      () async {
        SharedPreferences.setMockInitialValues({
          'telegram_enabled': true,
          'telegram_bot_token': 'PROGRESS_TOKEN',
          'telegram_last_chat_id': '445566',
        });

        final calls = <_RecordedTelegramCall>[];
        TelegramService.routineNotifyClientFactoryForTest =
            () => _FakeTelegramHttpClient(calls);

        const updates = [
          RoutineProgressUpdate(
            step: 0,
            maxSteps: 10,
            kind: 'skill_matched',
            message: 'Matched skill "WhatsApp Reply" (3 steps)',
          ),
          RoutineProgressUpdate(
            step: 1,
            maxSteps: 10,
            kind: 'phase',
            message: 'Asking AI for next action',
          ),
          RoutineProgressUpdate(
            step: 1,
            maxSteps: 10,
            kind: 'action',
            action: 'scroll',
            params: {'direction': 'down'},
            reasoning: 'Scrolling down chat list',
            message: 'Scroll down -> succeeded',
            success: true,
            llmDurationMs: 1200,
          ),
          RoutineProgressUpdate(
            step: 2,
            maxSteps: 10,
            kind: 'action',
            action: 'type_text',
            params: {'text': 'Hello Alice'},
            reasoning: 'Sending reply to Alice',
            message: 'Type "Hello Alice" -> succeeded',
            success: true,
            llmDurationMs: 1400,
          ),
          RoutineProgressUpdate(
            step: 3,
            maxSteps: 10,
            kind: 'action',
            action: 'scroll',
            params: {'direction': 'down'},
            reasoning: 'Scroll failed to advance',
            message: 'Scroll down -> failed',
            success: false,
            llmDurationMs: 900,
          ),
          RoutineProgressUpdate(
            step: 3,
            maxSteps: 10,
            kind: 'recovery',
            message: 'Recovering: Press back',
          ),
          RoutineProgressUpdate(
            step: 4,
            maxSteps: 10,
            kind: 'evaluator',
            message: 'Evaluator check: success criteria not yet met',
            reasoning: 'Need to return to inbox',
            llmDurationMs: 800,
          ),
          RoutineProgressUpdate(
            step: 5,
            maxSteps: 10,
            kind: 'action',
            action: 'done',
            message: 'Replied to Alice.',
            success: true,
          ),
        ];

        AutonomousRoutine routineWithLevel(RoutineTelegramNotifyLevel level) =>
            AutonomousRoutine(
              id: 'r_${level.name}',
              name: 'Level ${level.shortLabel}',
              description: '',
              personaId: 'general_assistant',
              goalPrompt: 'Test goal',
              successCriteria: 'Done',
              telegramNotifyLevel: level,
            );

        // 1. Off and Basic emit 0 progress steps
        for (final level in [
          RoutineTelegramNotifyLevel.off,
          RoutineTelegramNotifyLevel.basic,
        ]) {
          final routine = routineWithLevel(level);
          for (final u in updates) {
            expect(
              TelegramService.shouldEmitProgressForLevel(level, u),
              isFalse,
            );
            await TelegramService.notifyRoutineProgress(
              routine: routine,
              update: u,
            );
          }
          expect(calls, isEmpty);
        }

        // 2. Important: skill_matched, type_text, failed scroll, recovery (4 updates)
        final importantRoutine =
            routineWithLevel(RoutineTelegramNotifyLevel.important);
        for (final u in updates) {
          await TelegramService.notifyRoutineProgress(
            routine: importantRoutine,
            update: u,
          );
        }
        expect(calls.length, 4);
        final importantTexts =
            calls.map((c) => c.jsonBody!['text'].toString()).toList();
        expect(importantTexts[0], contains('Matched skill "WhatsApp Reply"'));
        expect(importantTexts[1], contains('Type "Hello Alice"'));
        expect(importantTexts[1], isNot(contains('Sending reply to Alice')));
        expect(importantTexts[2], contains('Scroll down — FAILED'));
        expect(importantTexts[3], contains('Recovering: Press back'));

        // 3. Detailed: emits all 8 updates with reasoning and LLM duration badge
        calls.clear();
        final detailedRoutine =
            routineWithLevel(RoutineTelegramNotifyLevel.detailed);
        for (final u in updates) {
          await TelegramService.notifyRoutineProgress(
            routine: detailedRoutine,
            update: u,
          );
        }
        expect(calls.length, updates.length);
        final detailedTexts =
            calls.map((c) => c.jsonBody!['text'].toString()).toList();
        expect(detailedTexts[1], contains('Asking AI for next action'));
        expect(
          detailedTexts[3],
          allOf(
            contains('Type "Hello Alice"'),
            contains('(1.4s LLM)'),
            contains('Sending reply to Alice'),
          ),
        );
        expect(detailedTexts[6], contains('Evaluator check'));
        expect(detailedTexts[7], contains('Signal done'));
      },
    );

    test(
      'RoutineSchedulerService gates triggered lifecycle and step updates by routine.telegramNotifyLevel',
      () async {
        SharedPreferences.setMockInitialValues({
          'telegram_enabled': true,
          'telegram_bot_token': 'SCHED_TOKEN',
          'telegram_last_chat_id': '334455',
        });

        final calls = <_RecordedTelegramCall>[];
        TelegramService.routineNotifyClientFactoryForTest =
            () => _FakeTelegramHttpClient(calls);

        const offRoutine = AutonomousRoutine(
          id: 'sched_tg_off',
          name: 'Quiet Routine',
          description: '',
          personaId: 'general_assistant',
          goalPrompt: 'Run quietly',
          successCriteria: 'Done',
          telegramNotifyLevel: RoutineTelegramNotifyLevel.off,
        );
        const importantRoutine = AutonomousRoutine(
          id: 'sched_tg_important',
          name: 'Notified Routine',
          description: '',
          personaId: 'general_assistant',
          goalPrompt: 'Check messages',
          successCriteria: 'Done',
          telegramNotifyLevel: RoutineTelegramNotifyLevel.important,
        );

        RoutineService().configureForTest(
          initialRoutines: const [offRoutine, importantRoutine],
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
            RoutineSchedulerService().emitRoutineProgress(
              routine,
              const RoutineProgressUpdate(
                step: 1,
                maxSteps: 5,
                kind: 'phase',
                message: 'Asking AI for next action',
              ),
            );
            RoutineSchedulerService().emitRoutineProgress(
              routine,
              const RoutineProgressUpdate(
                step: 1,
                maxSteps: 5,
                kind: 'action',
                action: 'open_app',
                params: {'app_name': 'WhatsApp'},
                message: 'Open app "WhatsApp" -> succeeded',
                success: true,
              ),
            );
            return 'All caught up.';
          },
        );

        // Automated trigger with telegramNotifyLevel == off -> 0 calls
        await RoutineSchedulerService().triggerRoutine(
          offRoutine.id,
          isManual: false,
          triggerType: 'new_notification',
        );
        await TelegramService.flushRoutineNotificationQueueForTest();
        expect(calls, isEmpty);

        // Automated trigger with telegramNotifyLevel == important -> Triggered + Open app + Completed (phase skipped)
        await RoutineSchedulerService().triggerRoutine(
          importantRoutine.id,
          isManual: false,
          triggerType: 'new_notification',
        );
        await TelegramService.flushRoutineNotificationQueueForTest();

        expect(calls.length, 3);
        final texts = calls.map((c) => c.jsonBody!['text'].toString()).toList();
        expect(texts[0], allOf(contains('Triggered'), contains('Notified Routine')));
        expect(texts[1], contains('Open app "WhatsApp"'));
        expect(texts[2], allOf(contains('Completed'), contains('All caught up.')));
      },
    );

    test(
      'handleIncomingCallbackForTest persists chatId and sendRoutineTestMessage validates & delivers',
      () async {
        final calls = <_RecordedTelegramCall>[];
        TelegramService.routineNotifyClientFactoryForTest =
            () => _FakeTelegramHttpClient(calls);

        final missingToken = await TelegramService.sendRoutineTestMessage();
        expect(missingToken.ok, isFalse);
        expect(missingToken.statusMessage, contains('Bot Token'));

        final missingChat = await TelegramService.sendRoutineTestMessage(
          botTokenOverride: 'CB_TOKEN',
        );
        expect(missingChat.ok, isFalse);
        expect(missingChat.statusMessage, contains('Chat ID'));

        final telegram = TelegramService(
          ActionHandler(),
          _FakeEcosystemAiService(),
          clientFactory: () => _FakeTelegramHttpClient(calls),
        )..configureForTest(botToken: 'CB_TOKEN');
        addTearDown(telegram.dispose);

        await telegram.handleIncomingCallbackForTest(
          'cb_persist_1',
          '777111222',
          'msg_99',
          'routine_toggle:routine_morning_brief',
        );

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('telegram_last_chat_id'), '777111222');

        final testResult = await TelegramService.sendRoutineTestMessage();
        expect(testResult.ok, isTrue);
        expect(
          calls.last.jsonBody?['chat_id'],
          '777111222',
        );
        expect(
          calls.last.jsonBody?['text'].toString(),
          contains('routine notifications are connected'),
        );
      },
    );

    test(
      'Telegram HITL multi-checkpoint reply_to_message routing, hitl_choice, sensitive redaction, hitlOnly & screenshot toggle',
      () async {
        final calls = <_RecordedTelegramCall>[];
        SharedPreferences.setMockInitialValues({
          'telegram_enabled': true,
          'telegram_bot_token': 'HITL_TOKEN',
          'telegram_last_chat_id': 'hitl_chat',
        });
        TelegramService.routineNotifyClientFactoryForTest =
            () => _FakeTelegramHttpClient(calls);
        TelegramService.resetRoutineNotificationsForTest();
        HitlSettingsService().configureForTest(
          timeoutMinutes: 10,
          allowScreenshots: false,
        );

        // 1. hitlOnly suppresses automated lifecycle/progress notifications
        await TelegramService.notifyRoutineActivity(
          routineName: 'OTP Helper',
          event: 'triggered',
          notifyLevel: RoutineTelegramNotifyLevel.hitlOnly,
        );
        await TelegramService.notifyRoutineActivity(
          routineName: 'OTP Helper',
          event: 'completed',
          notifyLevel: RoutineTelegramNotifyLevel.hitlOnly,
        );
        await TelegramService.flushRoutineNotificationQueueForTest();
        expect(calls, isEmpty);
        expect(
          TelegramService.shouldEmitProgressForLevel(
            RoutineTelegramNotifyLevel.hitlOnly,
            const RoutineProgressUpdate(
              step: 1,
              maxSteps: 5,
              kind: 'action',
              action: 'open_app',
              message: 'Opened app',
              success: true,
            ),
          ),
          isFalse,
        );

        int sharedMsgSeq = 500;
        final telegram = TelegramService(
          ActionHandler(),
          _FakeEcosystemAiService(),
          clientFactory: () => _FakeTelegramHttpClient(
            calls,
            nextMessageId: () => ++sharedMsgSeq,
          ),
        )..configureForTest(
            botToken: 'HITL_TOKEN',
            lastActiveChatId: 'hitl_chat',
          );
        addTearDown(telegram.dispose);

        // 2. Concurrent checkpoints + reply_to_message targeted resolution
        final fOtp = telegram.requestHumanInput(
          HumanInputRequest(
            id: 'req_otp_1',
            question: 'Enter 6-digit OTP',
            inputType: HumanInputType.text,
            includeScreenshot: true,
            screenshotBase64: base64Encode([1, 2, 3, 4]),
            sensitive: true,
            taskTitle: 'Bank Transfer',
          ),
        );
        await Future.delayed(const Duration(milliseconds: 20));
        // allowScreenshots == false -> NO sendPhoto call uploaded!
        expect(calls.where((c) => c.endpoint == 'sendPhoto'), isEmpty);
        expect(calls.length, 1);
        final otpMsgId = '501'; // _FakeTelegramHttpClient first id = 501

        final fChoice = telegram.requestHumanInput(
          HumanInputRequest(
            id: 'req_choice_2',
            question: 'Which inbox?',
            inputType: HumanInputType.choice,
            options: const ['Work Email', 'Personal Email'],
            taskTitle: 'Send Summary',
          ),
        );
        await Future.delayed(const Duration(milliseconds: 20));
        expect(telegram.openCheckpointCount, 2);

        // Swipe-reply specifically to OTP message ID (first checkpoint!)
        await telegram.handleIncomingMessageForTest(
          'hitl_chat',
          '847291',
          messageId: 'in_otp_reply',
          replyToMessageId: otpMsgId,
        );
        final otpResp = await fOtp;
        expect(otpResp.answered, isTrue);
        expect(otpResp.value, '847291');
        expect(telegram.openCheckpointCount, 1);
        // Secret must NEVER be echoed back in outgoing Telegram ack/edit!
        for (final c in calls) {
          expect(c.jsonBody?['text']?.toString() ?? '', isNot(contains('847291')));
        }

        // Resolve choice checkpoint via inline callback button
        await telegram.handleIncomingCallbackForTest(
          'cb_choice_1',
          'hitl_chat',
          '502',
          'hitl_choice:req_choice_2:1',
        );
        final choiceResp = await fChoice;
        expect(choiceResp.answered, isTrue);
        expect(choiceResp.value, 'Personal Email');
        expect(telegram.openCheckpointCount, 0);

        // 3. Enabling screenshots allows sendPhoto in sendHumanNotification
        HitlSettingsService().configureForTest(allowScreenshots: true);
        final notifyOk = await telegram.sendHumanNotification(
          HumanNotificationRequest(
            message: 'Uploaded receipt',
            includeScreenshot: true,
            screenshotBase64: base64Encode([9, 8, 7]),
            taskTitle: 'Expenses',
          ),
        );
        expect(notifyOk, isTrue);
        expect(calls.where((c) => c.endpoint == 'sendPhoto').length, 1);
      },
    );
  });

  group('Telegram Native Audio, Routine Media & Attachment Deduplication', () {
    test(
      'sendAudioFile hits sendAudio endpoint and notifyRoutineMedia gates by notifyLevel',
      () async {
        SharedPreferences.setMockInitialValues({
          'telegram_enabled': true,
          'telegram_bot_token': 'MEDIA_TOKEN',
          'telegram_last_chat_id': '889900',
        });

        final calls = <_RecordedTelegramCall>[];
        final telegram = TelegramService(
          ActionHandler(),
          _FakeEcosystemAiService(),
          clientFactory: () => _FakeTelegramHttpClient(calls),
        )..configureForTest(botToken: 'MEDIA_TOKEN', lastActiveChatId: '889900');
        addTearDown(telegram.dispose);

        final audioFile = File('${tempDir.path}/clip.m4a');
        await audioFile.writeAsBytes([1, 2, 3, 4, 5, 6]);
        final audioOk = await telegram.sendAudioFile(
          '889900',
          audioFile.path,
          caption: 'Voice note',
        );
        expect(audioOk, isTrue);
        final audioCall = calls.lastWhere((c) => c.endpoint == 'sendAudio');
        expect(audioCall.fields['chat_id'], '889900');
        expect(audioCall.fields['caption'], 'Voice note');
        expect(audioCall.fileSizes['audio'], 6);

        calls.clear();

        // Off level blocks notifyRoutineMedia
        const offRoutine = AutonomousRoutine(
          id: 'r_media_off',
          name: 'Quiet Media',
          description: '',
          personaId: 'general_assistant',
          goalPrompt: 'Take photo',
          successCriteria: 'Done',
          telegramNotifyLevel: RoutineTelegramNotifyLevel.off,
        );
        final skipped = await TelegramService.notifyRoutineMedia(
          routine: offRoutine,
          attachment: TaskAttachment(
            path: sampleMediaFile.path,
            fileName: 'vacation_sunset.jpg',
            mediaType: 'photo',
            sourceTool: 'deliver_media',
          ),
        );
        expect(skipped, isFalse);
        expect(calls.where((c) => c.endpoint == 'sendPhoto'), isEmpty);

        // Important level permits notifyRoutineMedia
        const importantRoutine = AutonomousRoutine(
          id: 'r_media_important',
          name: 'Camera Routine',
          description: '',
          personaId: 'general_assistant',
          goalPrompt: 'Take photo',
          successCriteria: 'Done',
          telegramNotifyLevel: RoutineTelegramNotifyLevel.important,
        );
        final sent = await TelegramService.notifyRoutineMedia(
          routine: importantRoutine,
          attachment: TaskAttachment(
            path: sampleMediaFile.path,
            fileName: 'vacation_sunset.jpg',
            mediaType: 'photo',
            caption: 'Routine photo',
            sourceTool: 'deliver_media',
          ),
        );
        expect(sent, isTrue);
        expect(calls.where((c) => c.endpoint == 'sendPhoto').length, 1);
      },
    );

    test(
      'ActionHandler execute_task propagates attachments and Telegram deduplicates deliveredLive uploads',
      () async {
        HardwareSettingsService().configureForTest(
          allowBackgroundCamera: true,
          skipDiskIo: true,
        );
        DeviceToolsService().configureForTest(
          handler: (method, args) async {
            if (method == 'takePhoto') {
              return {
                'success': true,
                'path': sampleMediaFile.path,
                'fileName': 'vacation_sunset.jpg',
                'lens': 'back',
                'sizeBytes': 8,
              };
            }
            return {'success': true};
          },
        );
        addTearDown(() => DeviceToolsService().configureForTest(handler: null));

        await PersonaService().setAutoPersonaMode(false);
        await PersonaService().setActivePersona('general_assistant');

        int taskStep = 0;
        final ai = _FakeEcosystemAiService(
          chatResponder: ({
            required message,
            systemPromptAppendix,
            memoryContext,
            ecosystemContext,
            historyOverride,
          }) =>
              jsonEncode({
                'action': 'execute_task',
                'params': {'goal': message},
                'response': 'Taking photo now...',
              }),
          taskResponder: (systemPrompt, prompt) {
            taskStep++;
            if (taskStep == 1) {
              return jsonEncode({
                'action': 'take_photo',
                'params': {'lens': 'back'},
                'reasoning': 'Capture camera photo',
              });
            }
            if (taskStep == 2) {
              return jsonEncode({
                'action': 'deliver_media',
                'params': {
                  'path': 'latest_capture',
                  'caption': 'Live photo',
                },
                'reasoning': 'Send photo directly back to Telegram',
              });
            }
            return jsonEncode({
              'action': 'done',
              'params': {'summary': 'Photo sent!'},
              'reasoning': 'Done',
            });
          },
        );

        final calls = <_RecordedTelegramCall>[];
        final telegram = TelegramService(
          ActionHandler(),
          ai,
          clientFactory: () => _FakeTelegramHttpClient(calls),
        )..configureForTest(botToken: 'PHOTO_TOKEN', lastActiveChatId: 'chat_99');
        addTearDown(telegram.dispose);

        await telegram.handleIncomingMessageForTest(
          'chat_99',
          'Take a photo and share with me',
          messageId: 'in_photo_1',
        );

        // Uploaded exactly once live via onDeliverMedia (not duplicated by _dispatchActionResultMedia)
        final photoCalls = calls.where((c) => c.endpoint == 'sendPhoto').toList();
        expect(photoCalls.length, 1);
        expect(photoCalls.single.fields['caption'], 'Live photo');
      },
    );
  });
}
