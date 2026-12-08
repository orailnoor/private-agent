import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/screens/about_screen.dart';
import 'package:private_agent/screens/settings_screen.dart';
import 'package:private_agent/services/action_handler.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/telegram_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const accessibilityChannel = MethodChannel('com.privateagent/accessibility');
  const permissionsChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );

  Map<String, dynamic>? mockVersionPayload;
  String? copiedClipboardText;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    mockVersionPayload = null;
    copiedClipboardText = null;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
      switch (call.method) {
        case 'getAppVersionInfo':
          return mockVersionPayload;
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

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (MethodCall call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map<dynamic, dynamic>?;
        copiedClipboardText = args?['text']?.toString();
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> scrollAndTap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  group('AboutScreen', () {
    testWidgets('displays live Android version info from MethodChannel', (
      WidgetTester tester,
    ) async {
      mockVersionPayload = {
        'versionName': '2.4.0-beta.3',
        'versionCode': '2150',
        'packageName': 'com.orailnoor.privateagent.beta',
      };

      await tester.pumpWidget(
        MaterialApp(
          home: AboutScreen(
            screenAutomationService: ScreenAutomationService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('v2.4.0-beta.3 (2150)'), findsOneWidget);
      expect(find.text('com.orailnoor.privateagent.beta'), findsOneWidget);
      expect(find.textContaining('YouTube'), findsNothing);
      expect(find.textContaining('youtu'), findsNothing);
    });

    testWidgets('falls back cleanly when native version channel returns null', (
      WidgetTester tester,
    ) async {
      mockVersionPayload = null;

      await tester.pumpWidget(
        MaterialApp(
          home: AboutScreen(
            screenAutomationService: ScreenAutomationService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(AppVersionInfo.fallback().formattedVersion),
        findsOneWidget,
      );
    });

    testWidgets(
      'launches repository, releases, markdown docs, and contributor GitHub URLs',
      (WidgetTester tester) async {
        final launchedUrls = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            home: AboutScreen(
              initialVersionInfo: const AppVersionInfo(
                versionName: '1.1.0',
                buildNumber: '2033',
                packageName: 'com.orailnoor.privateagent',
              ),
              uriLauncher: (uri) async {
                launchedUrls.add(uri.toString());
                return true;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Hero buttons
        await scrollAndTap(tester, find.text('Releases'));
        await scrollAndTap(tester, find.text('GitHub Repo'));

        // Updates & Repository section
        await scrollAndTap(tester, find.text('Releases & Updates'));
        await scrollAndTap(tester, find.text('Source Repository'));
        await scrollAndTap(tester, find.text('Report an Issue'));

        // Essential Help & Documentation markdown pages
        await scrollAndTap(tester, find.text('User & Setup Guide'));
        await scrollAndTap(tester, find.text('Knowledge Base Index'));
        await scrollAndTap(tester, find.text('Technical Reference'));
        await scrollAndTap(tester, find.text('Release & Upgrade Guide'));

        // Credits & Attribution GitHub links
        expect(find.text('Nozel Rosario'), findsOneWidget);
        expect(find.text('Orailnoor'), findsOneWidget);
        expect(find.text('Tech Jarves'), findsOneWidget);
        expect(find.text('GitHub Profile'), findsNWidgets(3));

        await scrollAndTap(tester, find.text('GitHub Profile').at(0));
        await scrollAndTap(tester, find.text('nozelrosario/private-ai-agent'));
        await scrollAndTap(tester, find.text('GitHub Profile').at(1));
        await scrollAndTap(tester, find.text('orailnoor/private-agent'));
        await scrollAndTap(tester, find.text('GitHub Profile').at(2));

        expect(launchedUrls, [
          AboutProjectLinks.releasesUrl,
          AboutProjectLinks.repositoryUrl,
          AboutProjectLinks.releasesUrl,
          AboutProjectLinks.repositoryUrl,
          AboutProjectLinks.issuesUrl,
          AboutProjectLinks.readmeDocUrl,
          AboutProjectLinks.knowledgeBaseIndexUrl,
          AboutProjectLinks.technicalReferenceUrl,
          AboutProjectLinks.releaseGuideUrl,
          AboutProjectLinks.maintainerProfileUrl,
          AboutProjectLinks.repositoryUrl,
          AboutProjectLinks.originalAuthorProfileUrl,
          AboutProjectLinks.originalRepositoryUrl,
          AboutProjectLinks.techJarvesProfileUrl,
        ]);
      },
    );

    testWidgets('copies build info to clipboard and renders cleanly at 320px width', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: AboutScreen(
            initialVersionInfo: AppVersionInfo(
              versionName: '1.1.0',
              buildNumber: '2033',
              packageName: 'com.orailnoor.privateagent',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Copy Build Info'));
      await tester.pumpAndSettle();

      expect(copiedClipboardText, contains('v1.1.0 (2033)'));
      expect(copiedClipboardText, contains('com.orailnoor.privateagent'));
      expect(find.text('Build info copied to clipboard'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('opens AboutScreen from SettingsScreen and returns on back', (
      WidgetTester tester,
    ) async {
      CustomSkillService().configureForTest(
        initialSkills: [
          CustomSkill(
            id: 'skill_test',
            name: 'Test Skill',
            description: 'Sample skill',
          ),
        ],
        skipDiskIo: true,
      );
      PersonaService().configureForTest(
        initialPersonas: [
          AgentPersona(
            id: 'general_assistant',
            name: 'General Assistant',
            description: 'Default persona',
            isDefault: true,
          ),
        ],
        activePersonaId: 'general_assistant',
        skipDiskIo: true,
      );

      final aiService = AiService();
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

      await scrollAndTap(tester, find.text('About, Docs & Credits'));

      expect(find.text('Help & Documentation'), findsOneWidget);
      expect(find.text('Credits & Attribution'), findsOneWidget);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Help & Documentation'), findsNothing);
    });
  });
}
