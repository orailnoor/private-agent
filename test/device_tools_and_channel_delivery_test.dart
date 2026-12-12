import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:installed_apps/app_info.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/agent_tool.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/hitl_request.dart';
import 'package:private_agent/services/agent_tool_registry.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/alarm_service.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/services/communication_service.dart';
import 'package:private_agent/services/contacts_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/device_tools_service.dart';
import 'package:private_agent/services/hardware_settings_service.dart';
import 'package:private_agent/services/hitl_settings_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/shizuku_service.dart';
import 'package:private_agent/services/skill_memory_service.dart';
import 'package:private_agent/services/system_control_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/services/task_queue_service.dart';

class _FakeAppInfo implements AppInfo {
  @override
  final String name;
  @override
  final String packageName;

  _FakeAppInfo(this.name, this.packageName);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAppLauncherService extends AppLauncherService {
  final List<AppInfo> fakeApps;

  _FakeAppLauncherService([List<AppInfo>? apps])
      : fakeApps = apps ??
            [
              _FakeAppInfo('Camera', 'com.android.camera'),
              _FakeAppInfo('WhatsApp', 'com.whatsapp'),
              _FakeAppInfo('Telegram', 'org.telegram.messenger'),
            ];

  @override
  Future<List<AppInfo>> getInstalledApps() async => fakeApps;
}

class _FakeContactsService extends ContactsService {
  final List<({String name, String? phone, String? email})> createdContacts = [];

  @override
  Future<String> searchAndFormat(String query) async {
    if (query.toLowerCase().contains('alice')) {
      return 'Found 1 contact(s):\n• Alice - +15550101\n';
    }
    return 'No contacts found matching "$query".';
  }

  @override
  Future<({bool success, String message})> createContact({
    required String name,
    String? phone,
    String? email,
  }) async {
    createdContacts.add((name: name, phone: phone, email: email));
    return (
      success: true,
      message: 'Created contact "$name" (${phone ?? "no phone"}).',
    );
  }
}

class _FakeShizukuService extends ShizukuService {
  bool available = true;
  bool granted = true;
  final List<String> commandsRun = [];

  @override
  bool get hasPermission => granted;

  @override
  Future<bool> checkAvailability() async => available;

  @override
  Future<String> runCommand(String command) async {
    commandsRun.add(command);
    return 'ok: $command';
  }

  @override
  Future<String> toggleWifi(bool enable) async =>
      'wifi ${enable ? 'enabled' : 'disabled'}';

  @override
  Future<String> toggleBluetooth(bool enable) async =>
      'bluetooth ${enable ? 'enabled' : 'disabled'}';
}

class _FakeSystemControlService extends SystemControlService {
  @override
  Future<String> setVolume(int level) async => 'Volume set to $level%';

  @override
  Future<String> setBrightness(int level) async => 'Brightness set to $level%';
}

class _FakeAlarmService extends AlarmService {
  @override
  Future<String> setAlarm({
    required int hour,
    required int minute,
    String? label,
  }) async =>
      'Alarm set for $hour:${minute.toString().padLeft(2, '0')}';

  @override
  Future<String> setTimer({required int seconds, String? label}) async =>
      'Timer set for $seconds seconds';
}

class _ScriptedAiService extends AiService {
  final List<String> responses;
  final List<String> recordedSystemPrompts = [];
  final List<String> recordedPrompts = [];
  int _index = 0;

  _ScriptedAiService(this.responses);

  @override
  bool get isConfigured => true;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    recordedSystemPrompts.add(systemPrompt);
    recordedPrompts.add(prompt);
    final reply = _index < responses.length
        ? responses[_index++]
        : jsonEncode({
            'action': 'done',
            'params': {'summary': 'Completed.'},
            'reasoning': 'Done',
          });
    return AiResponse(reply, 100);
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
  late File samplePhotoFile;
  late File sampleAudioFile;
  late List<({String method, Map<String, dynamic> args})> deviceToolCalls;
  late bool accessibilityRunning;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('device_tools_test_');
    samplePhotoFile = File('${tempDir.path}/capture_photo.jpg');
    await samplePhotoFile.writeAsBytes([255, 216, 255, 224, 10, 20, 30, 40]);
    sampleAudioFile = File('${tempDir.path}/voice_clip.m4a');
    await sampleAudioFile.writeAsBytes([0, 0, 0, 24, 102, 116, 121, 112]);

    deviceToolCalls = [];
    accessibilityRunning = true;

    HitlSettingsService().configureForTest(
      timeoutMinutes: 2,
      allowScreenshots: true,
    );
    HardwareSettingsService().configureForTest(
      allowBackgroundCamera: true,
      allowBackgroundMic: true,
      allowBackgroundLocation: true,
      syncedBuiltinCatalogVersion:
          HardwareSettingsService.currentBuiltinCatalogVersion,
      syncedPersonaVersion:
          HardwareSettingsService.currentBuiltinCatalogVersion,
      dismissedBuiltinSkillIds: const {},
      skipDiskIo: true,
    );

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
          return accessibilityRunning;
        case 'isBackgroundServiceRunning':
        case 'isScreenInteractive':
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
        case 'getCurrentPackage':
          return 'com.privateagent.test';
        case 'dumpScreen':
          return [
            {
              'text': 'Home screen',
              'contentDescription': '',
              'className': 'android.widget.TextView',
              'isClickable': false,
              'isEditable': false,
              'isScrollable': false,
              'bounds': {'left': 0, 'top': 0, 'right': 500, 'bottom': 100},
              'index': 0,
              'depth': 0,
            },
          ];
        default:
          return null;
      }
    });

    DeviceToolsService().configureForTest(
      handler: (method, args) async {
        deviceToolCalls.add((method: method, args: args));
        switch (method) {
          case 'listFiles':
            return {
              'files': [
                {
                  'path': 'workspace/notes.md',
                  'name': 'notes.md',
                  'sizeBytes': 42,
                },
              ],
              'safFolders': [
                {'alias': 'docs', 'name': 'Documents'},
              ],
            };
          case 'fileExists':
            final path = args['path']?.toString() ?? '';
            return {
              'exists': path == 'downloads/report.txt' ||
                  path == 'workspace/notes.md',
              'isWorkspace': path.startsWith('workspace/'),
            };
          case 'readFile':
            return {
              'success': true,
              'content': 'Meeting notes line 1',
              'charsRead': 19,
              'truncated': false,
            };
          case 'writeFile':
            return {
              'success': true,
              'path': args['path'],
              'sizeBytes': (args['content']?.toString() ?? '').length,
            };
          case 'deleteFile':
            return {'success': true};
          case 'queryDeviceMedia':
            return [
              {
                'uri': 'content://media/external/images/media/101',
                'name': 'IMG_latest.jpg',
                'mediaType': 'photo',
              },
            ];
          case 'takePhoto':
            return {
              'success': true,
              'path': samplePhotoFile.path,
              'fileName': 'capture_photo.jpg',
              'lens': args['lens'] ?? 'back',
              'sizeBytes': 8,
            };
          case 'recordAudio':
            return {
              'success': true,
              'path': sampleAudioFile.path,
              'fileName': 'voice_clip.m4a',
              'durationSeconds': args['durationSeconds'] ?? 10,
            };
          case 'toggleFlashlight':
            return {
              'success': true,
              'enabled': args['state'] != 'off',
            };
          case 'getDeviceStatus':
            return {
              'batteryPercent': 84,
              'isCharging': false,
              'networkType': 'wifi',
              'wifiConnected': true,
            };
          case 'getLocation':
            return {
              'success': true,
              'latitude': 37.421998,
              'longitude': -122.084,
              'accuracyMeters': 12.0,
              'address': '1600 Amphitheatre Pkwy',
            };
          case 'clipboardRead':
            return {'success': true, 'isEmpty': false, 'text': 'OTP-9941'};
          case 'clipboardWrite':
            return {'success': true};
          case 'setRingerMode':
            return {'success': true};
          case 'setDnd':
            return {'success': true};
          case 'readNotifications':
            return {
              'enabled': true,
              'count': 1,
              'notifications': [
                {'pkg': 'com.whatsapp', 'title': 'Bob', 'text': 'See you at 5!'},
              ],
            };
          case 'readSms':
            return {
              'success': true,
              'count': 1,
              'messages': [
                {'address': 'Alice', 'body': 'On my way'},
              ],
            };
          case 'readCallLog':
            return {
              'success': true,
              'count': 1,
              'calls': [
                {'name': 'Mom', 'type': 'missed'},
              ],
            };
          default:
            return {'success': true};
        }
      },
    );

    CustomSkillService().configureForTest(
      initialSkills: [],
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );
    PersonaService().configureForTest(
      initialPersonas: [
        AgentPersona(
          id: 'general_assistant',
          name: 'General Assistant',
          description: 'Default assistant',
          isDefault: true,
        ),
      ],
      activePersonaId: 'general_assistant',
      isAutoPersonaMode: false,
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
    DeviceToolsService().configureForTest(handler: null);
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

  group('AgentToolRegistry Prompting & Dispatch', () {
    test('builds origin-aware task-loop prompt and excludes deliver_media from single-step', () {
      final registry = AgentToolRegistry();

      final telegramPrompt = registry.buildTaskLoopToolsPrompt(
        origin: TaskOriginContext.telegram(chatId: '42'),
      );
      expect(telegramPrompt, contains('ORIGIN CHANNEL: Telegram'));
      expect(telegramPrompt, contains('take_photo'));
      expect(telegramPrompt, contains('deliver_media'));
      expect(telegramPrompt, contains('latest_capture'));
      expect(telegramPrompt, contains('list_files'));
      expect(telegramPrompt, contains('read_notifications'));
      expect(telegramPrompt, contains('read_sms'));
      expect(telegramPrompt, contains('read_call_log'));
      expect(telegramPrompt, contains('set_ringer_mode'));
      expect(telegramPrompt, contains('set_dnd'));

      final singleStepPrompt = registry.buildSingleStepToolsPrompt();
      expect(singleStepPrompt, contains('take_photo'));
      expect(singleStepPrompt, contains('get_device_status'));
      expect(singleStepPrompt, isNot(contains('deliver_media:')));
    });

    test('dispatches file, camera, audio, torch, telemetry, location, clipboard, comms, and OS tools', () async {
      final fakeContacts = _FakeContactsService();
      final fakeShizuku = _FakeShizukuService();
      final registry = AgentToolRegistry(
        appLauncher: _FakeAppLauncherService(),
        contacts: fakeContacts,
        shizuku: fakeShizuku,
        systemControl: _FakeSystemControlService(),
        alarm: _FakeAlarmService(),
        communication: CommunicationService(),
        screenAutomation: ScreenAutomationService(),
      );
      final origin = TaskOriginContext.homeChat();

      expect(
        (await registry.executeTool('list_files', {'root': 'all'}, originContext: origin)).success,
        isTrue,
      );
      expect(
        (await registry.executeTool('query_media', {'media_type': 'photo'}, originContext: origin))
            .message,
        contains('IMG_latest.jpg'),
      );
      expect(
        (await registry.executeTool('read_file', {'path': 'workspace/notes.md'}, originContext: origin))
            .message,
        contains('Meeting notes line 1'),
      );
      expect(
        (await registry.executeTool(
          'write_file',
          {'path': 'workspace/new.txt', 'content': 'hello'},
          originContext: origin,
        ))
            .success,
        isTrue,
      );
      expect(
        (await registry.executeTool('toggle_flashlight', {'state': 'on'}, originContext: origin))
            .message,
        contains('ON'),
      );
      expect(
        (await registry.executeTool('get_device_status', {}, originContext: origin)).message,
        contains('84'),
      );
      expect(
        (await registry.executeTool('get_location', {}, originContext: origin)).message,
        contains('37.421998'),
      );
      expect(
        (await registry.executeTool('clipboard_read', {}, originContext: origin)).message,
        contains('OTP-9941'),
      );
      expect(
        (await registry.executeTool('clipboard_write', {'text': 'hi'}, originContext: origin))
            .success,
        isTrue,
      );
      expect(
        (await registry.executeTool('read_notifications', {}, originContext: origin)).message,
        contains('See you at 5!'),
      );
      expect(
        (await registry.executeTool('read_sms', {}, originContext: origin)).message,
        contains('On my way'),
      );
      expect(
        (await registry.executeTool('read_call_log', {}, originContext: origin)).message,
        contains('Mom'),
      );
      expect(
        (await registry.executeTool('list_installed_apps', {'query': 'tele'}, originContext: origin))
            .message,
        contains('org.telegram.messenger'),
      );
      expect(
        (await registry.executeTool(
          'create_contact',
          {'name': 'Charlie', 'phone': '+15550909'},
          originContext: origin,
        ))
            .success,
        isTrue,
      );
      expect(fakeContacts.createdContacts.single.name, 'Charlie');
      expect(
        (await registry.executeTool('set_ringer_mode', {'mode': 'vibrate'}, originContext: origin))
            .success,
        isTrue,
      );
      expect(
        (await registry.executeTool('set_dnd', {'enabled': true}, originContext: origin)).success,
        isTrue,
      );
      expect(
        (await registry.executeTool('run_adb_command', {'command': 'dumpsys battery'}, originContext: origin))
            .message,
        contains('ok: dumpsys battery'),
      );
      expect(
        deviceToolCalls.map((c) => c.method),
        containsAll([
          'listFiles',
          'queryDeviceMedia',
          'readFile',
          'writeFile',
          'toggleFlashlight',
          'getDeviceStatus',
          'getLocation',
          'clipboardRead',
          'clipboardWrite',
          'readNotifications',
          'readSms',
          'readCallLog',
          'setRingerMode',
          'setDnd',
        ]),
      );
    });
  });

  group('HITL Safety & Background Hardware Gates', () {
    test('gates delete_file and non-workspace overwrite while keeping scratch deletes and workspace writes seamless', () async {
      final registry = AgentToolRegistry();
      final origin = TaskOriginContext.homeChat();
      final confirmations = <String>[];

      // 1. workspace/tmp/ delete skips confirmation
      final scratchDel = await registry.executeTool(
        'delete_file',
        {'path': 'workspace/tmp/scratch.txt'},
        originContext: origin,
        confirmAction: (q) async {
          confirmations.add(q);
          return false;
        },
      );
      expect(scratchDel.success, isTrue);
      expect(confirmations, isEmpty);

      // 2. Non-scratch delete requires confirmation
      final blockedDel = await registry.executeTool(
        'delete_file',
        {'path': 'downloads/important.pdf'},
        originContext: origin,
        confirmAction: (q) async {
          confirmations.add(q);
          return false;
        },
      );
      expect(blockedDel.success, isFalse);
      expect(confirmations.length, 1);

      final approvedDel = await registry.executeTool(
        'delete_file',
        {'path': 'downloads/important.pdf'},
        originContext: origin,
        confirmAction: (q) async {
          confirmations.add(q);
          return true;
        },
      );
      expect(approvedDel.success, isTrue);
      expect(confirmations.length, 2);

      // 3. Overwriting existing file in workspace skips confirmation
      confirmations.clear();
      final workspaceOverwrite = await registry.executeTool(
        'write_file',
        {'path': 'workspace/notes.md', 'content': 'updated'},
        originContext: origin,
        confirmAction: (q) async {
          confirmations.add(q);
          return false;
        },
      );
      expect(workspaceOverwrite.success, isTrue);
      expect(confirmations, isEmpty);

      // 4. Overwriting existing file outside workspace requires confirmation
      final externalOverwrite = await registry.executeTool(
        'write_file',
        {'path': 'downloads/report.txt', 'content': 'updated'},
        originContext: origin,
        confirmAction: (q) async {
          confirmations.add(q);
          return false;
        },
      );
      expect(externalOverwrite.success, isFalse);
      expect(confirmations.length, 1);
    });

    test('blocks background camera, mic, and location in automated routines when disabled in HardwareSettingsService', () async {
      HardwareSettingsService().configureForTest(
        allowBackgroundCamera: false,
        allowBackgroundMic: false,
        allowBackgroundLocation: false,
      );
      final registry = AgentToolRegistry();
      final bgOrigin = TaskOriginContext.routine(isManual: false);
      final interactiveOrigin = TaskOriginContext.telegram(chatId: '1');

      expect(
        (await registry.executeTool('take_photo', {}, originContext: bgOrigin)).success,
        isFalse,
      );
      expect(
        (await registry.executeTool('record_audio', {}, originContext: bgOrigin)).success,
        isFalse,
      );
      expect(
        (await registry.executeTool('get_location', {}, originContext: bgOrigin)).success,
        isFalse,
      );

      // Interactive requests still work regardless of background toggles
      expect(
        (await registry.executeTool('take_photo', {}, originContext: interactiveOrigin)).success,
        isTrue,
      );
      expect(
        (await registry.executeTool('record_audio', {}, originContext: interactiveOrigin)).success,
        isTrue,
      );
      expect(
        (await registry.executeTool('get_location', {}, originContext: interactiveOrigin)).success,
        isTrue,
      );
    });
  });

  group('End-to-End Origin-Channel Delivery (TaskExecutor)', () {
    test('Telegram "take a photo and share with me" delivers back to Telegram with zero ask_human or WhatsApp calls, even without Accessibility', () async {
      accessibilityRunning = false;
      final ai = _ScriptedAiService([
        jsonEncode({
          'action': 'take_photo',
          'params': {'lens': 'back'},
          'reasoning': 'Capture photo directly via Camera2',
        }),
        jsonEncode({
          'action': 'deliver_media',
          'params': {
            'path': 'latest_capture',
            'caption': 'Here is your photo',
          },
          'reasoning': 'Deliver photo directly to originating Telegram chat',
        }),
        jsonEncode({
          'action': 'done',
          'params': {'summary': 'Captured photo and shared it with you on Telegram.'},
          'reasoning': 'Completed',
        }),
      ]);

      final delivered = <TaskAttachment>[];
      var askHumanCount = 0;

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: _FakeAppLauncherService(),
        shizukuService: _FakeShizukuService(),
        originContext: TaskOriginContext.telegram(chatId: 'tg_42'),
        hitlChannelLabel: 'Telegram',
        onDeliverMedia: (att) async {
          delivered.add(att);
          return true;
        },
        onHumanInputRequired: (req) async {
          askHumanCount++;
          return const HumanInputResponse(answered: false, timedOut: false);
        },
      );

      final result = await executor.executeTask(
        'Click a photo via camera and share with me',
      );

      expect(result, contains('Telegram'));
      expect(askHumanCount, 0);
      expect(delivered.length, 1);
      expect(delivered.single.mediaType, 'photo');
      expect(delivered.single.path, samplePhotoFile.path);
      expect(delivered.single.caption, 'Here is your photo');
      expect(executor.lastTaskAttachments.length, 1);
      expect(executor.lastTaskAttachments.single.deliveredLive, isTrue);

      // Verify system prompt injected origin rules & dynamic tools
      expect(
        ai.recordedSystemPrompts.first,
        contains('ORIGIN CHANNEL: Telegram'),
      );
      expect(ai.recordedSystemPrompts.first, contains('deliver_media'));

      // Dynamic tools must not poison rigid UI SkillMemory cache
      final saved = await SkillMemoryService().findSkill(
        'Click a photo via camera and share with me',
      );
      expect(saved, isNull);
    });

    test('In-App Chat captures and attaches photo in lastTaskAttachments without triggering Telegram', () async {
      final ai = _ScriptedAiService([
        jsonEncode({
          'action': 'take_photo',
          'params': {'lens': 'front'},
          'reasoning': 'Capture selfie via Camera2',
        }),
        jsonEncode({
          'action': 'deliver_media',
          'params': {'path': 'latest_capture'},
          'reasoning': 'Attach photo to In-App Chat reply',
        }),
        jsonEncode({
          'action': 'done',
          'params': {'summary': 'Attached photo in chat.'},
          'reasoning': 'Done',
        }),
      ]);

      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: _FakeAppLauncherService(),
        shizukuService: _FakeShizukuService(),
        originContext: TaskOriginContext.homeChat(),
        hitlChannelLabel: 'In-App',
      );

      await executor.executeTask('Take a selfie and show me');

      expect(executor.lastTaskAttachments.length, 1);
      expect(executor.lastTaskAttachments.single.mediaType, 'photo');
      expect(executor.lastTaskAttachments.single.path, samplePhotoFile.path);
      expect(executor.lastTaskAttachments.single.deliveredLive, isFalse);
      expect(
        ai.recordedSystemPrompts.first,
        contains('ORIGIN CHANNEL: In-App Chat'),
      );
    });

    test('explicit external WhatsApp target does not force deliver_media back to Telegram', () async {
      final ai = _ScriptedAiService([
        jsonEncode({
          'action': 'take_photo',
          'params': {'lens': 'back'},
          'reasoning': 'Take photo for Alice on WhatsApp',
        }),
        jsonEncode({
          'action': 'done',
          'params': {'summary': 'Prepared photo for WhatsApp recipient Alice.'},
          'reasoning': 'Done',
        }),
      ]);

      final delivered = <TaskAttachment>[];
      final executor = TaskExecutor(
        aiService: ai,
        screenService: ScreenAutomationService(),
        appLauncher: _FakeAppLauncherService(),
        shizukuService: _FakeShizukuService(),
        originContext: TaskOriginContext.telegram(chatId: 'tg_42'),
        onDeliverMedia: (att) async {
          delivered.add(att);
          return true;
        },
      );

      await executor.executeTask('Take a photo and send it on WhatsApp to Alice');

      expect(delivered, isEmpty);
      expect(
        executor.lastTaskAttachments.where((a) => a.sourceTool == 'deliver_media'),
        isEmpty,
      );
    });
  });

  group('Non-Destructive Built-In Skill & Persona Upgrade Sync', () {
    test('seeds missing built-ins without overwriting user edits or resurrecting dismissed skills', () async {
      final hw = HardwareSettingsService()
        ..configureForTest(
          syncedBuiltinCatalogVersion: 1,
          syncedPersonaVersion: 1,
          dismissedBuiltinSkillIds: {'toggle_flashlight'},
          skipDiskIo: true,
        );

      final editedWhatsapp = CustomSkill(
        id: 'whatsapp_send',
        name: 'My Customized WhatsApp',
        description: 'User modified description',
        isSystemTemplate: true,
        steps: [
          RecipeStep(stepNumber: 1, instruction: 'Custom step'),
        ],
      );
      final userSkill = CustomSkill(
        id: 'user_custom_1',
        name: 'My Custom Workflow',
        description: 'Private workflow',
      );

      final skillService = CustomSkillService()
        ..configureForTest(
          initialSkills: [editedWhatsapp, userSkill],
          directoryProvider: () async => tempDir,
          skipDiskIo: true,
        );

      final existingPersona = AgentPersona(
        id: 'general_assistant',
        name: 'General Assistant',
        description: 'Default',
        isDefault: true,
        assignedSkillIds: ['whatsapp_send', 'user_custom_1'],
      );
      final personaService = PersonaService()
        ..configureForTest(
          initialPersonas: [existingPersona],
          activePersonaId: 'general_assistant',
          directoryProvider: () async => tempDir,
          skipDiskIo: true,
        );

      final added = await skillService.syncBuiltInTemplates(settings: hw);
      await personaService.syncDefaultPersonaSkillLinks(settings: hw);

      expect(added, contains('capture_and_share_photo'));
      expect(added, contains('save_note_to_file'));
      expect(added, contains('find_and_share_file'));
      expect(added, contains('device_health_check'));
      expect(added, contains('read_unread_notifications'));
      expect(added, contains('record_and_share_audio'));
      expect(added, contains('share_current_location'));
      expect(added, isNot(contains('toggle_flashlight')));

      // Existing customized skill & private skill preserved verbatim
      expect(
        skillService.getSkillById('whatsapp_send')?.name,
        'My Customized WhatsApp',
      );
      expect(skillService.getSkillById('user_custom_1'), isNotNull);
      // Dismissed built-in stays deleted
      expect(skillService.getSkillById('toggle_flashlight'), isNull);

      // General Assistant gained new built-in links without dropping user_custom_1 or adding dismissed skill
      final syncedGeneral = personaService.getPersonaById('general_assistant')!;
      expect(syncedGeneral.assignedSkillIds, contains('user_custom_1'));
      expect(
        syncedGeneral.assignedSkillIds,
        contains('capture_and_share_photo'),
      );
      expect(
        syncedGeneral.assignedSkillIds,
        isNot(contains('toggle_flashlight')),
      );

      // resetToDefaults restores dismissed built-ins
      await skillService.resetToDefaults();
      expect(skillService.getSkillById('toggle_flashlight'), isNotNull);
      expect(hw.dismissedBuiltinSkillIds, isEmpty);
    });
  });
}
