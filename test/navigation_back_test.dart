import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/persona_memory.dart';
import 'package:private_agent/screens/onboarding_screen.dart';
import 'package:private_agent/screens/settings_screen.dart';
import 'package:private_agent/screens/skills_personas_screen.dart';
import 'package:private_agent/services/action_handler.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/task_queue_service.dart';
import 'package:private_agent/services/telegram_service.dart';

class _StubFetchAiService extends AiService {
  final Completer<List<String>> fetchCompleter;
  _StubFetchAiService(this.fetchCompleter);

  @override
  String get apiKey => 'sk-test-key';

  @override
  String get baseUrl => 'https://api.deepseek.com';

  @override
  Future<List<String>> fetchAvailableModels(String baseUrl, String apiKey) {
    return fetchCompleter.future;
  }
}

Future<void> _simulateAndroidBack(WidgetTester tester) async {
  final bytes = const JSONMethodCodec().encodeMethodCall(
    const MethodCall('popRoute'),
  );
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage('flutter/navigation', bytes, (_) {});
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const accessibilityChannel = MethodChannel('com.privateagent/accessibility');
  const permissionsChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;
  late int moveTaskToBackCalls;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('nav_back_test_');
    moveTaskToBackCalls = 0;

    CustomSkillService().configureForTest(
      initialSkills: [
        CustomSkill(
          id: 'skill_test',
          name: 'Test Skill',
          description: 'Sample skill for navigation test',
        ),
      ],
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );

    PersonaService().configureForTest(
      initialPersonas: [
        AgentPersona(
          id: 'general_assistant',
          name: 'General Assistant',
          description: 'Default omni persona',
          isDefault: true,
        ),
      ],
      activePersonaId: 'general_assistant',
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );

    PersonaMemoryService().configureForTest(
      initialMemories: {
        'general_assistant': PersonaMemoryState(personaId: 'general_assistant'),
      },
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );

    RoutineService().configureForTest(
      initialRoutines: const [],
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );

    TaskQueueService().configureForTest();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (MethodCall call) async {
      return tempDir.path;
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
      switch (call.method) {
        case 'moveTaskToBack':
          moveTaskToBackCalls++;
          return true;
        case 'isServiceRunning':
        case 'isIgnoringBatteryOptimizations':
        case 'canScheduleExactAlarms':
        case 'canUseFullScreenIntent':
        case 'logToNative':
          return true;
        case 'checkOverlayPermission':
        case 'isNotificationAccessEnabled':
          return false;
        case 'checkNativePermissions':
          return <String, bool>{
            'android.permission.RECEIVE_SMS': false,
            'android.permission.READ_CALL_LOG': false,
          };
        default:
          return null;
      }
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionsChannel, (MethodCall call) async {
      if (call.method == 'checkPermissionStatus') {
        return 0;
      }
      return null;
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  void setViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  group('Android Back Button & Header Sync', () {
    testWidgets(
      'pops nested screens back to root before minimizing on root',
      (WidgetTester tester) async {
        setViewport(tester, const Size(540, 900));
        final aiService = AiService();
        final actionHandler = ActionHandler();
        final telegramService = TelegramService(actionHandler, aiService);
        final scaffoldKey = GlobalKey<ScaffoldState>();

        await tester.pumpWidget(
          MaterialApp(
            home: PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, result) {
                if (didPop) return;
                if (scaffoldKey.currentState?.isDrawerOpen == true) {
                  scaffoldKey.currentState?.closeDrawer();
                } else {
                  ScreenAutomationService().moveTaskToBack();
                }
              },
              child: Scaffold(
                key: scaffoldKey,
                appBar: AppBar(title: const Text('Root Home')),
                drawer: const Drawer(child: Text('Home Drawer')),
                body: Builder(
                  builder: (ctx) => Column(
                    children: [
                      ElevatedButton(
                        onPressed: () => Navigator.push(
                          ctx,
                          MaterialPageRoute(
                            builder: (_) => SettingsScreen(
                              aiService: aiService,
                              shizukuService: actionHandler.shizuku,
                              screenAutomationService:
                                  actionHandler.screenAutomation,
                              telegramService: telegramService,
                            ),
                          ),
                        ),
                        child: const Text('Open Settings'),
                      ),
                      ElevatedButton(
                        onPressed: () => Navigator.push(
                          ctx,
                          MaterialPageRoute(
                            builder: (_) =>
                                SkillsPersonasScreen(aiService: aiService),
                          ),
                        ),
                        child: const Text('Open Hub'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Open drawer and press Android back: closes drawer without minimizing app
        scaffoldKey.currentState!.openDrawer();
        await tester.pumpAndSettle();
        expect(find.text('Home Drawer'), findsOneWidget);

        await _simulateAndroidBack(tester);
        expect(find.text('Home Drawer'), findsNothing);
        expect(moveTaskToBackCalls, 0);

        // 2. Push Settings -> SkillsPersonasScreen -> New sheet -> PersonaEditorScreen,
        //    then pop each layer via Android back button
        await tester.tap(find.text('Open Settings'));
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Personas'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Personas'));
        await tester.pumpAndSettle();
        expect(find.text('Personas & Skills Hub'), findsOneWidget);

        // Open adaptive New sheet, dismiss via Android back
        await tester.tap(find.text('New'));
        await tester.pumpAndSettle();
        expect(find.text('Create Manually'), findsOneWidget);

        await _simulateAndroidBack(tester);
        expect(find.text('Create Manually'), findsNothing);
        expect(find.text('Personas & Skills Hub'), findsOneWidget);
        expect(moveTaskToBackCalls, 0);

        // Open Create Persona editor, pop back through Hub -> Settings -> Root
        await tester.tap(find.text('New'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Create Manually'));
        await tester.pumpAndSettle();
        expect(find.text('Create Persona'), findsOneWidget);

        await _simulateAndroidBack(tester);
        expect(find.text('Create Persona'), findsNothing);
        expect(find.text('Personas & Skills Hub'), findsOneWidget);
        expect(moveTaskToBackCalls, 0);

        await _simulateAndroidBack(tester);
        expect(find.text('Personas & Skills Hub'), findsNothing);
        expect(find.text('Settings'), findsOneWidget);
        expect(moveTaskToBackCalls, 0);

        await _simulateAndroidBack(tester);
        expect(find.text('Settings'), findsNothing);
        expect(find.text('Root Home'), findsOneWidget);
        expect(moveTaskToBackCalls, 0);

        // 3. Push SkillsPersonasScreen and verify Android back matches AppBar header back
        await tester.tap(find.text('Open Hub'));
        await tester.pumpAndSettle();
        expect(find.text('Personas & Skills Hub'), findsOneWidget);

        await _simulateAndroidBack(tester);
        expect(find.text('Personas & Skills Hub'), findsNothing);
        expect(find.text('Root Home'), findsOneWidget);
        expect(moveTaskToBackCalls, 0);

        await tester.tap(find.text('Open Hub'));
        await tester.pumpAndSettle();
        expect(find.text('Personas & Skills Hub'), findsOneWidget);

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text('Personas & Skills Hub'), findsNothing);
        expect(find.text('Root Home'), findsOneWidget);
        expect(moveTaskToBackCalls, 0);

        // 4. Pressing Android back while on root with drawer closed minimizes app
        await _simulateAndroidBack(tester);
        expect(moveTaskToBackCalls, 1);
      },
    );

    testWidgets(
      'OnboardingScreen steps back on Android back before minimizing at step 0',
      (WidgetTester tester) async {
        setViewport(tester, const Size(540, 1100));

        await tester.pumpWidget(
          const MaterialApp(
            home: OnboardingScreen(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Get Started'), findsOneWidget);

        // Move to step 1 (Permissions)
        await tester.tap(find.text('Get Started'));
        await tester.pumpAndSettle();
        expect(find.text('Configure Permissions'), findsOneWidget);

        // Android back should return to step 0 instead of closing/minimizing
        await _simulateAndroidBack(tester);
        expect(find.text('Get Started'), findsOneWidget);
        expect(moveTaskToBackCalls, 0);

        // Android back on step 0 minimizes to background
        await _simulateAndroidBack(tester);
        expect(moveTaskToBackCalls, 1);
      },
    );

    testWidgets(
      'SettingsScreen model fetch spinner cannot pop SettingsScreen on Android back',
      (WidgetTester tester) async {
        setViewport(tester, const Size(540, 900));
        final completer = Completer<List<String>>();
        final aiService = _StubFetchAiService(completer);
        final actionHandler = ActionHandler();
        final telegramService = TelegramService(actionHandler, aiService);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => Navigator.push(
                    ctx,
                    MaterialPageRoute(
                      builder: (_) => SettingsScreen(
                        aiService: aiService,
                        shizukuService: actionHandler.shizuku,
                        screenAutomationService: actionHandler.screenAutomation,
                        telegramService: telegramService,
                      ),
                    ),
                  ),
                  child: const Text('Go Settings'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Go Settings'));
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Fetch'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Fetch'));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // System back while loading spinner is active should NOT dismiss spinner or pop Settings
        final bytes = const JSONMethodCodec().encodeMethodCall(
          const MethodCall('popRoute'),
        );
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage('flutter/navigation', bytes, (_) {});
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Settings'), findsOneWidget);

        // Completing fetch closes only the spinner and opens model picker on SettingsScreen
        completer.complete(['deepseek-chat']);
        await tester.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Select a Model'), findsOneWidget);
        expect(find.text('Settings'), findsOneWidget);

        // System back now dismisses the model picker dialog, staying on SettingsScreen
        await _simulateAndroidBack(tester);
        expect(find.text('Select a Model'), findsNothing);
        expect(find.text('Settings'), findsOneWidget);
      },
    );
  });
}
