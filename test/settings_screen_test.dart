import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/screens/settings_screen.dart';
import 'package:private_agent/services/action_handler.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/device_tools_service.dart';
import 'package:private_agent/services/hardware_settings_service.dart';
import 'package:private_agent/services/hitl_settings_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/telegram_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const accessibilityChannel = MethodChannel('com.privateagent/accessibility');
  const permissionsChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );

  late int isServiceRunningCalls;
  late bool accessibilityEnabledResponse;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    isServiceRunningCalls = 0;
    accessibilityEnabledResponse = true;

    CustomSkillService().configureForTest(
      initialSkills: [
        CustomSkill(
          id: 'skill_test',
          name: 'Test Skill',
          description: 'Sample skill for settings test',
        ),
      ],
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
      skipDiskIo: true,
    );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
      switch (call.method) {
        case 'isServiceRunning':
          isServiceRunningCalls++;
          return accessibilityEnabledResponse;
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

  tearDown(() {
    DeviceToolsService().configureForTest(handler: null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionsChannel, null);
  });

  Widget buildTestSettingsScreen() {
    final aiService = AiService();
    final actionHandler = ActionHandler();
    final telegramService = TelegramService(actionHandler, aiService);
    return MaterialApp(
      home: SettingsScreen(
        aiService: aiService,
        shizukuService: actionHandler.shizuku,
        screenAutomationService: actionHandler.screenAutomation,
        telegramService: telegramService,
      ),
    );
  }

  group('SettingsScreen scroll behavior', () {
    testWidgets(
      'scrolls cleanly to the bottom and back to the top without sticking or bouncing back',
      (WidgetTester tester) async {
        await tester.pumpWidget(buildTestSettingsScreen());
        await tester.pumpAndSettle();

        expect(find.byType(SingleChildScrollView), findsOneWidget);
        expect(find.byType(ListView), findsNothing);
        expect(find.text('Appearance').hitTestable(), findsOneWidget);

        final scrollViewFinder = find.byType(SingleChildScrollView);
        final scrollView = tester.widget<SingleChildScrollView>(scrollViewFinder);
        final controller = scrollView.controller!;

        expect(controller.position.pixels, 0.0);
        expect(controller.position.maxScrollExtent, greaterThan(1500.0));

        // Scroll all the way down to the bottom.
        final maxExtent = controller.position.maxScrollExtent;
        for (var i = 0;
            i < 25 && controller.position.pixels < maxExtent;
            i++) {
          await tester.drag(scrollViewFinder, const Offset(0, -500));
          await tester.pumpAndSettle();
        }

        expect(controller.position.pixels, closeTo(maxExtent, 0.5));
        expect(find.text('About, Docs & Credits').hitTestable(), findsOneWidget);
        expect(find.text('Releases & Updates').hitTestable(), findsOneWidget);
        expect(find.text('Source Repository').hitTestable(), findsOneWidget);
        expect(find.textContaining('YouTube'), findsNothing);

        // Extra downward drag at the bottom should stay clamped without trapping upward drags.
        await tester.drag(scrollViewFinder, const Offset(0, -300));
        await tester.pumpAndSettle();
        expect(controller.position.pixels, closeTo(maxExtent, 0.5));

        // Now scroll up: the very first upward drag must immediately decrease pixels
        // and must not bounce back to maxScrollExtent.
        await tester.drag(scrollViewFinder, const Offset(0, 350));
        await tester.pumpAndSettle();
        expect(controller.position.pixels, lessThan(maxExtent - 200.0));

        // Continue scrolling all the way back up to the top.
        for (var i = 0; i < 25 && controller.position.pixels > 0.0; i++) {
          await tester.drag(scrollViewFinder, const Offset(0, 500));
          await tester.pumpAndSettle();
        }

        expect(controller.position.pixels, closeTo(0.0, 0.5));
        expect(find.text('Appearance').hitTestable(), findsOneWidget);
        expect(isServiceRunningCalls, 1);
      },
    );

    testWidgets(
      'displays cached accessibility status without re-querying during scroll',
      (WidgetTester tester) async {
        accessibilityEnabledResponse = false;

        await tester.pumpWidget(buildTestSettingsScreen());
        await tester.pumpAndSettle();

        final scrollViewFinder = find.byType(SingleChildScrollView);
        final scrollView = tester.widget<SingleChildScrollView>(scrollViewFinder);
        final controller = scrollView.controller!;

        for (var i = 0;
            i < 20 &&
                find.text('Open Accessibility Settings').hitTestable().evaluate().isEmpty &&
                controller.position.pixels < controller.position.maxScrollExtent;
            i++) {
          await tester.drag(scrollViewFinder, const Offset(0, -300));
          await tester.pumpAndSettle();
        }

        expect(find.text('Screen Control is disabled').hitTestable(), findsOneWidget);
        expect(find.text('Open Accessibility Settings').hitTestable(), findsOneWidget);
        expect(isServiceRunningCalls, 1);
      },
    );

    testWidgets(
      'displays and persists HITL response timeout and screenshot privacy toggle',
      (WidgetTester tester) async {
        HitlSettingsService().configureForTest(
          timeoutMinutes: 10,
          allowScreenshots: true,
        );

        await tester.pumpWidget(buildTestSettingsScreen());
        await tester.pumpAndSettle();

        final scrollViewFinder = find.byType(SingleChildScrollView);
        final scrollView =
            tester.widget<SingleChildScrollView>(scrollViewFinder);
        final controller = scrollView.controller!;

        for (var i = 0;
            i < 20 &&
                find.text('Allow HITL Screenshots')
                    .hitTestable()
                    .evaluate()
                    .isEmpty &&
                controller.position.pixels < controller.position.maxScrollExtent;
            i++) {
          await tester.drag(scrollViewFinder, const Offset(0, -350));
          await tester.pumpAndSettle();
        }

        expect(
          find.text('HITL Response Timeout (ask_human)').hitTestable(),
          findsOneWidget,
        );
        final screenshotSwitch = find.text('Allow HITL Screenshots');
        expect(screenshotSwitch.hitTestable(), findsOneWidget);

        await tester.tap(screenshotSwitch);
        await tester.pumpAndSettle();

        expect(HitlSettingsService().allowScreenshots, isFalse);
      },
    );

    testWidgets(
      'displays Device Access & Storage (SAF) card and persists background camera toggle without nested ListView',
      (WidgetTester tester) async {
        HardwareSettingsService().configureForTest(
          allowBackgroundCamera: true,
          allowBackgroundMic: true,
          allowBackgroundLocation: true,
          skipDiskIo: true,
        );
        DeviceToolsService().configureForTest(
          handler: (method, args) async {
            if (method == 'getSafFolders') {
              return [
                {
                  'id': 'tree_notes',
                  'alias': 'notes',
                  'name': 'NotesFolder',
                  'canWrite': true,
                  'uri': 'content://tree/notes',
                },
              ];
            }
            if (method == 'isNotificationPolicyAccessGranted') {
              return true;
            }
            return {'success': true};
          },
        );

        await tester.pumpWidget(buildTestSettingsScreen());
        await tester.pumpAndSettle();

        expect(find.byType(ListView), findsNothing);
        final scrollViewFinder = find.byType(SingleChildScrollView);
        final scrollView =
            tester.widget<SingleChildScrollView>(scrollViewFinder);
        final controller = scrollView.controller!;

        for (var i = 0;
            i < 25 &&
                find.text('Allow Camera in Background Tasks')
                    .hitTestable()
                    .evaluate()
                    .isEmpty &&
                controller.position.pixels < controller.position.maxScrollExtent;
            i++) {
          await tester.drag(scrollViewFinder, const Offset(0, -350));
          await tester.pumpAndSettle();
        }

        expect(find.text('Device Access & Storage (SAF)'), findsOneWidget);
        expect(find.text('Approved SAF Folders'), findsOneWidget);
        expect(find.textContaining('NotesFolder'), findsOneWidget);

        final bgCameraSwitch = find.text('Allow Camera in Background Tasks');
        expect(bgCameraSwitch.hitTestable(), findsOneWidget);

        await tester.tap(bgCameraSwitch);
        await tester.pumpAndSettle();

        expect(HardwareSettingsService().allowBackgroundCamera, isFalse);
      },
    );
  });
}
