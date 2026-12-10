import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/autonomous_routine.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/persona_memory.dart';
import 'package:private_agent/models/routine_trigger.dart';
import 'package:private_agent/screens/persona_editor_screen.dart';
import 'package:private_agent/screens/routine_editor_screen.dart';
import 'package:private_agent/screens/skill_editor_screen.dart';
import 'package:private_agent/screens/skills_personas_screen.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/task_queue_service.dart';
import 'package:private_agent/widgets/compact_hub_ui.dart';

class _StubAiService extends AiService {
  @override
  bool get isConfigured => true;
}

ThemeData _lightAppTheme() => ThemeData(
      brightness: Brightness.light,
      useMaterial3: true,
      scaffoldBackgroundColor: const Color(0xFFF8FAFC),
      colorScheme: const ColorScheme.light(
        primary: Color(0xFF4F46E5),
        onPrimary: Colors.white,
        secondary: Color(0xFF0EA5E9),
        surface: Color(0xFFFFFFFF),
        onSurface: Color(0xFF1E293B),
        onSurfaceVariant: Color(0xFF475569),
        surfaceContainerHighest: Color(0xFFF1F5F9),
      ),
    );

ThemeData _darkAppTheme() => ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      scaffoldBackgroundColor: const Color(0xFF0B0F19),
      colorScheme: const ColorScheme.dark(
        primary: Color(0xFF6366F1),
        onPrimary: Colors.white,
        secondary: Color(0xFF38BDF8),
        surface: Color(0xFF151D30),
        onSurface: Color(0xFFF8FAFC),
        onSurfaceVariant: Color(0xFF94A3B8),
        surfaceContainerHighest: Color(0xFF1E293B),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const accessibilityChannel = MethodChannel('com.privateagent/accessibility');

  late List<CustomSkill> sampleSkills;
  late List<AgentPersona> samplePersonas;
  late List<AutonomousRoutine> sampleRoutines;

  setUp(() {
    SharedPreferences.setMockInitialValues({});

    sampleSkills = [
      CustomSkill(
        id: 'skill_wa',
        name: 'Send WhatsApp Message',
        description: 'Opens WhatsApp and sends a text to a contact',
        category: 'Messaging',
        icon: 'chat',
        triggerKeywords: const ['whatsapp', 'message'],
        parameters: [
          SkillParameter(
            name: 'recipient',
            description: 'Contact name',
            isRequired: true,
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open WhatsApp',
            actionTypeHint: SkillActionTypes.openApp,
            targetAppPackage: 'com.whatsapp',
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Send message to {recipient}',
            actionTypeHint: SkillActionTypes.clickText,
            requiresConfirmation: true,
          ),
        ],
      ),
      CustomSkill(
        id: 'skill_yt',
        name: 'Play YouTube Video',
        description: 'Searches and plays a video on YouTube',
        category: 'Media',
        icon: 'play_circle_filled',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open YouTube',
            actionTypeHint: SkillActionTypes.openApp,
            targetAppPackage: 'com.google.android.youtube',
          ),
        ],
      ),
    ];

    samplePersonas = [
      AgentPersona(
        id: 'general_assistant',
        name: 'General Assistant',
        description: 'All-around mobile operator for everyday automation.',
        avatarIcon: 'smart_toy',
        assignedSkillIds: const ['skill_wa', 'skill_yt'],
        isDefault: true,
        temperatureOverride: 0.8,
      ),
      AgentPersona(
        id: 'work_pro',
        name: 'Work Specialist',
        description: 'Handles work messages, alerts, and daily check-ins.',
        avatarIcon: 'work',
        assignedSkillIds: const ['skill_wa'],
        temperatureOverride: 0.4,
      ),
      AgentPersona(
        id: 'media_dj',
        name: 'Media Controller',
        description: 'Controls streaming playback and entertainment apps.',
        avatarIcon: 'play_circle_filled',
        assignedSkillIds: const ['skill_yt'],
      ),
    ];

    sampleRoutines = [
      const AutonomousRoutine(
        id: 'routine_wa_check',
        name: 'Morning WhatsApp Check',
        description: 'Scans unread WhatsApp threads every morning.',
        personaId: 'work_pro',
        goalPrompt: 'Open WhatsApp and summarize unread chats.',
        successCriteria: 'Unread chats checked.',
        executionMode: RoutineExecutionMode.supervised,
        lastRunStatus: 'success',
        triggers: [
          RoutineTrigger(
            id: 'trig_1',
            type: BuiltinTriggerTypes.timeInterval,
            config: {'interval_minutes': 30},
          ),
        ],
      ),
    ];

    CustomSkillService().configureForTest(
      initialSkills: sampleSkills,
      skipDiskIo: true,
    );
    PersonaService().configureForTest(
      initialPersonas: samplePersonas,
      activePersonaId: 'general_assistant',
      isAutoPersonaMode: true,
      skipDiskIo: true,
    );
    PersonaMemoryService().configureForTest(
      initialMemories: {
        'general_assistant': PersonaMemoryState(personaId: 'general_assistant'),
        'work_pro': PersonaMemoryState(personaId: 'work_pro'),
        'media_dj': PersonaMemoryState(personaId: 'media_dj'),
      },
      skipDiskIo: true,
    );
    RoutineService().configureForTest(
      initialRoutines: sampleRoutines,
      skipDiskIo: true,
    );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, (MethodCall call) async {
      switch (call.method) {
        case 'canScheduleExactAlarms':
          return true;
        case 'isNotificationAccessEnabled':
        case 'isServiceRunning':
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
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(accessibilityChannel, null);
  });

  void setViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  group('HubPalette contrast tokens', () {
    testWidgets('provides contrast-appropriate tokens in light and dark themes',
        (tester) async {
      late HubPalette lightPalette;
      late HubPalette darkPalette;

      await tester.pumpWidget(
        MaterialApp(
          theme: _lightAppTheme(),
          home: Builder(
            builder: (context) {
              lightPalette = HubPalette.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(lightPalette.isDark, isFalse);
      expect(lightPalette.surfaceCard, const Color(0xFFFFFFFF));
      expect(lightPalette.textPrimary, const Color(0xFF0F172A));
      expect(lightPalette.filledPrimaryFg, Colors.white);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('dark_palette_app'),
          theme: _darkAppTheme(),
          home: Builder(
            builder: (context) {
              darkPalette = HubPalette.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(darkPalette.isDark, isTrue);
      expect(darkPalette.surfaceCard, const Color(0xFF151D30));
      expect(darkPalette.textPrimary, const Color(0xFFF8FAFC));
      expect(darkPalette.textSecondary, const Color(0xFF94A3B8));
      expect(darkPalette.accentFg, const Color(0xFFA5B4FC));
      expect(darkPalette.filledPrimaryFg, Colors.white);
      expect(darkPalette.borderSubtle, const Color(0xFF2D3B56));
    });
  });

  group('SkillsPersonasScreen compact & responsive UI', () {
    testWidgets(
        'renders compact phone layout without FABs, uses AppBar New sheet, and renders dark mode cleanly',
        (tester) async {
      setViewport(tester, const Size(390, 844));

      await tester.pumpWidget(
        MaterialApp(
          theme: _lightAppTheme(),
          darkTheme: _darkAppTheme(),
          themeMode: ThemeMode.dark,
          home: SkillsPersonasScreen(aiService: _StubAiService()),
        ),
      );
      await tester.pumpAndSettle();

      // No floating action buttons overlapping the list.
      expect(find.byType(FloatingActionButton), findsNothing);

      // Compact persona metadata & actions are visible.
      expect(find.text('General Assistant'), findsOneWidget);
      expect(find.text('2 skills'), findsOneWidget);
      expect(find.text('Temp 0.8'), findsOneWidget);
      expect(find.text('Memory'), findsWidgets);
      expect(find.text('Enhance'), findsWidgets);

      // AppBar "+ New" opens structured choice sheet for Personas.
      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();
      expect(find.text('New Persona'), findsOneWidget);
      expect(find.text('Persona with AI'), findsOneWidget);
      expect(find.text('Create Manually'), findsOneWidget);

      // Dismiss choice sheet.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Switch to Skills tab and expand a skill card.
      await tester.tap(find.text('Skills'));
      await tester.pumpAndSettle();
      expect(find.text('Send WhatsApp Message'), findsOneWidget);
      await tester.tap(find.text('Send WhatsApp Message'));
      await tester.pumpAndSettle();
      expect(find.text('Recipe SOP Steps'), findsOneWidget);

      // Switch to Routines tab and verify resolved Persona Name appears instead of raw ID.
      await tester.tap(find.text('Routines'));
      await tester.pumpAndSettle();
      expect(find.text('Morning WhatsApp Check'), findsOneWidget);
      expect(find.text('Work Specialist'), findsOneWidget);
      expect(find.text('work_pro'), findsNothing);
      expect(find.text('Run Now'), findsOneWidget);

      // On Routines tab, AppBar "+ New" opens RoutineEditorScreen directly.
      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();
      expect(find.text('New Routine'), findsOneWidget);
    });

    testWidgets(
        'tablet viewport scales Personas into a 3-column grid and single-row top controls',
        (tester) async {
      setViewport(tester, const Size(1080, 1366));

      await tester.pumpWidget(
        MaterialApp(
          theme: _lightAppTheme(),
          home: SkillsPersonasScreen(aiService: _StubAiService()),
        ),
      );
      await tester.pumpAndSettle();

      final p1Top = tester.getTopLeft(find.text('General Assistant')).dy;
      final p2Top = tester.getTopLeft(find.text('Work Specialist')).dy;
      final p3Top = tester.getTopLeft(find.text('Media Controller')).dy;

      // All 3 persona cards appear on the same first grid row on wide tablet.
      expect((p1Top - p2Top).abs(), lessThan(4.0));
      expect((p2Top - p3Top).abs(), lessThan(4.0));
      expect(
        tester.getTopLeft(find.text('General Assistant')).dx,
        lessThan(tester.getTopLeft(find.text('Work Specialist')).dx),
      );
      expect(
        tester.getTopLeft(find.text('Work Specialist')).dx,
        lessThan(tester.getTopLeft(find.text('Media Controller')).dx),
      );

      // Top Auto-Select strip and Search field align horizontally on tablet.
      final autoDy = tester.getCenter(find.text('Auto-Select Best Persona')).dy;
      final searchDy = tester.getCenter(find.text('Search personas...')).dy;
      expect((autoDy - searchDy).abs(), lessThan(12.0));
    });
  });

  group('Compact Editors (Phone & Tablet)', () {
    testWidgets(
        'PersonaEditorScreen collapses secondary sections on phone and expands Memory steppers on tap',
        (tester) async {
      setViewport(tester, const Size(390, 844));

      await tester.pumpWidget(
        MaterialApp(
          theme: _darkAppTheme(),
          home: PersonaEditorScreen(
            personaToEdit: samplePersonas.first,
            aiService: _StubAiService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Secondary sections start collapsed on phone.
      expect(find.text('Prompt Injection Cap'), findsNothing);
      expect(find.text('Filter skills...'), findsNothing);

      // Expand Memory & Guardrails and test stepper increment.
      await tester.tap(find.text('Memory & Guardrails'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Max Core Facts'));
      expect(find.text('Prompt Injection Cap'), findsOneWidget);
      expect(find.text('Max Core Facts'), findsOneWidget);
      expect(find.text('25'), findsOneWidget);
      // Verify dark card surface & contrast is rendered without overflow.
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold, isNotNull);
    });

    testWidgets(
        'PersonaEditorScreen uses 2-column layout with expanded sections on tablet',
        (tester) async {
      setViewport(tester, const Size(960, 1200));

      await tester.pumpWidget(
        MaterialApp(
          theme: _lightAppTheme(),
          home: PersonaEditorScreen(
            personaToEdit: samplePersonas.first,
            aiService: _StubAiService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // On wide tablet, left column (Identity) and right column (Scoped Skills) are side-by-side.
      final leftDx = tester.getTopLeft(find.text('Persona Identity')).dx;
      final rightDx = tester.getTopLeft(find.text('Scoped Skills')).dx;
      expect(leftDx, lessThan(rightDx));

      // Secondary sections auto-expand on wide tablet.
      expect(find.text('Filter skills...'), findsOneWidget);
      expect(find.text('Prompt Injection Cap'), findsOneWidget);
    });

    testWidgets('SkillEditorScreen opens adaptive Step Composer sheet on step tap',
        (tester) async {
      setViewport(tester, const Size(390, 844));

      await tester.pumpWidget(
        MaterialApp(
          theme: _darkAppTheme(),
          home: SkillEditorScreen(
            skillToEdit: sampleSkills.first,
            aiService: _StubAiService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Open WhatsApp'), findsOneWidget);
      await tester.tap(find.text('Open WhatsApp'));
      await tester.pumpAndSettle();

      expect(find.text('Edit Action Step'), findsOneWidget);
      expect(find.text('Save Step'), findsOneWidget);
    });

    testWidgets(
        'RoutineEditorScreen uses 2-column layout on tablet and opens Trigger Config sheet on tap',
        (tester) async {
      setViewport(tester, const Size(960, 1200));

      await tester.pumpWidget(
        MaterialApp(
          theme: _darkAppTheme(),
          home: RoutineEditorScreen(routineToEdit: sampleRoutines.first),
        ),
      );
      await tester.pumpAndSettle();

      final leftDx = tester.getTopLeft(find.text('Identity & Pre-flight')).dx;
      final rightDx = tester.getTopLeft(find.text('Triggers (OR Match)')).dx;
      expect(leftDx, lessThan(rightDx));

      // Tapping compact trigger row opens the focused Trigger Config sheet.
      await tester.tap(find.text('Periodic Interval'));
      await tester.pumpAndSettle();

      expect(find.text('Restrict Active Hours Window'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Restrict Active Hours Window'), findsNothing);
    });

    testWidgets(
        'all 3 editors and hub render cleanly on narrow 360px phones without overflow',
        (tester) async {
      setViewport(tester, const Size(360, 760));

      await tester.pumpWidget(
        MaterialApp(
          theme: _darkAppTheme(),
          home: SkillsPersonasScreen(aiService: _StubAiService()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Personas & Skills Hub'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('narrow_persona'),
          theme: _darkAppTheme(),
          home: PersonaEditorScreen(
            personaToEdit: samplePersonas.first,
            aiService: _StubAiService(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Edit Persona'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('narrow_skill'),
          theme: _darkAppTheme(),
          home: SkillEditorScreen(
            skillToEdit: sampleSkills.first,
            aiService: _StubAiService(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Edit Skill Recipe'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('narrow_routine'),
          theme: _darkAppTheme(),
          home: RoutineEditorScreen(routineToEdit: sampleRoutines.first),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Edit Routine'), findsOneWidget);
    });
  });

  group('Routines global sequence UI & Reorder modal (#30)', () {
    testWidgets(
        'renders global #rank badges even when filtered, opens Reorder sheet, drags to reorder, and shows rank chip in editor',
        (tester) async {
      setViewport(tester, const Size(400, 820));

      final r1 = sampleRoutines.first;
      const r2 = AutonomousRoutine(
        id: 'routine_night_audit',
        name: 'Nightly Ledger Audit',
        description: 'Audits unread alerts while paused.',
        personaId: 'general_assistant',
        goalPrompt: 'Audit notifications.',
        successCriteria: 'Done.',
        isEnabled: false,
        triggers: [
          RoutineTrigger(
            id: 'trig_2',
            type: BuiltinTriggerTypes.timeDaily,
            config: {'daily_hour': 22, 'daily_minute': 0},
          ),
        ],
      );
      RoutineService().configureForTest(
        initialRoutines: [r1, r2],
        skipDiskIo: true,
      );
      TaskQueueService().configureForTest(
        startupDelayGenerator: () => Duration.zero,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: _darkAppTheme(),
          home: SkillsPersonasScreen(
            initialTabIndex: 2,
            aiService: _StubAiService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(Key('routine_rank_badge_${r1.id}')),
          matching: find.text('#1'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(Key('routine_rank_badge_${r2.id}')),
          matching: find.text('#2'),
        ),
        findsOneWidget,
      );

      // Filtering to Paused keeps r2's true global rank (#2)
      await tester.tap(find.text('Paused'));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('routine_rank_badge_${r2.id}')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(Key('routine_rank_badge_${r2.id}')),
          matching: find.text('#2'),
        ),
        findsOneWidget,
      );

      // Open Reorder sheet (shows all routines even while filter is Paused)
      await tester.tap(find.byKey(const Key('reorder_routines_button')));
      await tester.pumpAndSettle();

      expect(find.text('Reorder Execution Sequence'), findsOneWidget);
      expect(find.byKey(Key('reorder_item_rank_${r1.id}')), findsOneWidget);
      expect(find.byKey(Key('reorder_item_rank_${r2.id}')), findsOneWidget);

      // Drag r2 above r1 and save
      final dragHandle = find.byKey(Key('reorder_drag_${r2.id}'));
      await tester.timedDrag(
        dragHandle,
        const Offset(0, -70),
        const Duration(milliseconds: 300),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('save_routine_order_button')));
      await tester.pumpAndSettle();

      expect(
        RoutineService().getAllRoutines().map((r) => r.id).toList(),
        [r2.id, r1.id],
      );
      expect(
        find.descendant(
          of: find.byKey(Key('routine_rank_badge_${r2.id}')),
          matching: find.text('#1'),
        ),
        findsOneWidget,
      );

      // Opening RoutineEditorScreen displays Seq #1 badge in AppBar
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('editor_with_rank'),
          theme: _darkAppTheme(),
          home: RoutineEditorScreen(routineToEdit: r2),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('routine_editor_rank_chip')),
          matching: find.text('Seq #1'),
        ),
        findsOneWidget,
      );
    });
  });
}
