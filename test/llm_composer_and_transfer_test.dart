import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/autonomous_routine.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/transfer_bundle.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/evaluation_service.dart';
import 'package:private_agent/services/llm_composer_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/skill_router_service.dart';
import 'package:private_agent/services/transfer_bundle_service.dart';

class FakeAiService extends AiService {
  final String Function(String systemPrompt, String prompt) responder;

  FakeAiService(this.responder);

  @override
  bool get isConfigured => true;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    return AiResponse(responder(systemPrompt, prompt), 120);
  }
}

void main() {
  late CustomSkillService skillService;
  late PersonaService personaService;
  late RoutineService routineService;

  setUp(() {
    skillService = CustomSkillService();
    personaService = PersonaService();
    routineService = RoutineService();

    final baseSendSkill = CustomSkill(
      id: 'whatsapp_send',
      name: 'Send WhatsApp',
      description: 'Send WhatsApp message',
      category: 'Messaging',
      triggerKeywords: ['whatsapp', 'message'],
      isSystemTemplate: true,
      parameters: [
        SkillParameter(
          name: 'recipient',
          description: 'Contact name',
          isRequired: true,
        ),
        SkillParameter(
          name: 'message',
          description: 'Text body',
          isRequired: true,
        ),
      ],
      steps: [
        RecipeStep(
          stepNumber: 1,
          instruction: 'Open WhatsApp',
          actionTypeHint: SkillActionTypes.openApp,
        ),
        RecipeStep(
          stepNumber: 2,
          instruction: 'Send "{message}" to {recipient}',
          actionTypeHint: SkillActionTypes.clickText,
        ),
      ],
    );

    final unlockSkill = CustomSkill(
      id: 'unlock_phone',
      name: 'Unlock Phone',
      description: 'Swipes to unlock',
      category: 'System',
      steps: [
        RecipeStep(
          stepNumber: 1,
          instruction: 'Swipe up',
          actionTypeHint: SkillActionTypes.swipe,
        ),
      ],
    );

    skillService.configureForTest(
      initialSkills: [baseSendSkill, unlockSkill],
      skipDiskIo: true,
    );

    personaService.configureForTest(
      initialPersonas: [
        AgentPersona(
          id: 'general_assistant',
          name: 'General Assistant',
          description: 'Default omni persona',
          systemPromptModifier: 'Be helpful.',
          assignedSkillIds: ['whatsapp_send'],
          isDefault: true,
        ),
      ],
      activePersonaId: 'general_assistant',
      skipDiskIo: true,
    );

    routineService.configureForTest(
      initialRoutines: [
        const AutonomousRoutine(
          id: 'morning_check',
          name: 'Morning Check',
          description: 'Replies to urgent WhatsApp chats',
          personaId: 'general_assistant',
          unlockSkillId: 'unlock_phone',
          goalPrompt: 'Check WhatsApp',
          successCriteria: 'Done',
          isEnabled: false,
        ),
      ],
      skipDiskIo: true,
    );
  });

  group('Draft Isolation, In-Place Promotion & Rollback', () {
    test('draft skill is excluded from live catalog until promoted in-place, and supports rollback',
        () async {
      final draft = CustomSkill(
        id: 'draft_whatsapp_send_1',
        name: 'Send WhatsApp (Safer)',
        description: 'Enhanced with confirmation gate',
        category: 'Messaging',
        triggerKeywords: ['whatsapp', 'message'],
        parameters: [
          SkillParameter(name: 'recipient', description: 'Contact name'),
          SkillParameter(name: 'message', description: 'Body'),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open WhatsApp',
            actionTypeHint: SkillActionTypes.openApp,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Send "{message}" to {recipient}',
            actionTypeHint: SkillActionTypes.clickText,
            requiresConfirmation: true,
            confirmationMessage: 'Send "{message}" to {recipient}?',
          ),
        ],
        draftOfSkillId: 'whatsapp_send',
        enhancementRationale: 'Added confirmation gate.',
      );

      await skillService.saveDraft(draft);

      // Live queries must hide drafts
      expect(
        skillService.getAllSkills(includeDisabled: true).any((s) => s.isDraft),
        isFalse,
      );
      expect(skillService.getDraftSkills().length, 1);
      expect(skillService.getSkillsByIds(['whatsapp_send']).first.name,
          'Send WhatsApp');

      // Promote in-place: ID stays 'whatsapp_send', original snapshot saved
      final promoted = await skillService.promoteDraft('draft_whatsapp_send_1');
      expect(promoted, isNotNull);
      expect(promoted!.id, 'whatsapp_send');
      expect(promoted.name, 'Send WhatsApp (Safer)');
      expect(promoted.isSystemTemplate, isTrue);
      expect(promoted.isDraft, isFalse);
      expect(promoted.hasRollback, isTrue);
      expect(skillService.getDraftSkills(), isEmpty);

      // Rollback restores original fields under same ID
      final rolledBack = await skillService.rollbackSkill('whatsapp_send');
      expect(rolledBack, isNotNull);
      expect(rolledBack!.name, 'Send WhatsApp');
      expect(rolledBack.hasRollback, isFalse);
    });

    test('persona draft promotes in-place and updates activePersonaNotifier',
        () async {
      final draftPersona = AgentPersona(
        id: 'draft_persona_1',
        name: 'General Assistant Pro',
        description: 'Stricter verification',
        systemPromptModifier: 'Verify recipient before sending.',
        assignedSkillIds: ['whatsapp_send'],
        temperatureOverride: 0.4,
        draftOfPersonaId: 'general_assistant',
      );

      await personaService.saveDraft(draftPersona);
      expect(personaService.getAllPersonas().length, 1);
      expect(personaService.getDraftPersonas().length, 1);

      final promoted = await personaService.promoteDraft('draft_persona_1');
      expect(promoted, isNotNull);
      expect(promoted!.id, 'general_assistant');
      expect(promoted.isDefault, isTrue);
      expect(promoted.temperatureOverride, 0.4);
      expect(personaService.activePersonaNotifier.value?.name,
          'General Assistant Pro');

      final rolledBack =
          await personaService.rollbackPersona('general_assistant');
      expect(rolledBack!.name, 'General Assistant');
    });
  });

  group('Composable Skill Expansion & Cycle Protection', () {
    test('expands referenced sub-skills with parameter mapping and parent confirmation',
        () async {
      final composite = CustomSkill(
        id: 'notify_team',
        name: 'Notify Team',
        description: 'Unlocks then sends WhatsApp alert',
        parameters: [
          SkillParameter(name: 'lead', description: 'Team lead'),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Run unlock',
            actionTypeHint: SkillActionTypes.useSkill,
            referencedSkillId: 'unlock_phone',
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Send WhatsApp to {lead}',
            actionTypeHint: SkillActionTypes.useSkill,
            referencedSkillId: 'whatsapp_send',
            parameterMappings: const {
              'recipient': '{lead}',
              'message': 'Standup starting now',
            },
            requiresConfirmation: true,
            confirmationMessage: 'Notify {lead}?',
          ),
        ],
      );
      await skillService.saveSkill(composite);

      final expanded = skillService.resolveExpandedSteps(
        composite,
        parameters: {'lead': 'Maya'},
      );

      expect(expanded.warnings, isEmpty);
      expect(expanded.steps.length, 3);
      expect(expanded.steps[0].step.instruction, 'Swipe up');
      expect(expanded.steps[0].isFromSubSkill, isTrue);
      // Parent confirmation checkpoint propagates onto first expanded step
      expect(expanded.steps[1].step.requiresConfirmation, isTrue);
      expect(
        expanded.steps[2].applyParameters(expanded.steps[2].step.instruction),
        'Send "Standup starting now" to Maya',
      );
    });

    test('terminates safely with warning on circular skill reference A -> B -> A',
        () async {
      final skillA = CustomSkill(
        id: 'cycle_a',
        name: 'Cycle A',
        description: 'Calls B',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Call B',
            actionTypeHint: SkillActionTypes.useSkill,
            referencedSkillId: 'cycle_b',
          ),
        ],
      );
      final skillB = CustomSkill(
        id: 'cycle_b',
        name: 'Cycle B',
        description: 'Calls A',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Call A',
            actionTypeHint: SkillActionTypes.useSkill,
            referencedSkillId: 'cycle_a',
          ),
        ],
      );
      await skillService.saveSkill(skillA);
      await skillService.saveSkill(skillB);

      final result = skillService.resolveExpandedSteps(skillA);
      expect(result.hasWarnings, isTrue);
      expect(result.warnings.first.toLowerCase(), contains('cycle'));
    });
  });

  group('LLM Composer & Evaluation Services', () {
    test('parses <think>-wrapped skill generation with duplicate warnings and sub-skill reuse',
        () async {
      final fakeAi = FakeAiService((_, __) {
        return '''
<think>Checking existing catalog for overlap...</think>
```json
{
  "skill": {
    "id": "quick_ping_boss",
    "name": "Ping Manager",
    "description": "Unlocks phone and pings manager on WhatsApp",
    "icon": "chat",
    "category": "Messaging",
    "trigger_keywords": ["ping manager", "message boss"],
    "parameters": [
      {"name": "boss", "description": "Manager name", "type": "string", "is_required": true}
    ],
    "steps": [
      {
        "step_number": 1,
        "instruction": "Reuse unlock flow",
        "action_type_hint": "use_skill",
        "referenced_skill_id": "unlock_phone"
      },
      {
        "step_number": 2,
        "instruction": "Send ping via WhatsApp",
        "action_type_hint": "use_skill",
        "referenced_skill_id": "whatsapp_send",
        "parameter_mappings": {"recipient": "{boss}", "message": "Status update"},
        "requires_confirmation": true
      }
    ]
  },
  "rationale": "Reused existing unlock and WhatsApp skills to avoid duplication.",
  "duplicate_warnings": [
    {
      "entity_type": "skill",
      "existing_id": "whatsapp_send",
      "existing_name": "Send WhatsApp",
      "reason": "Covers sending WhatsApp messages directly",
      "suggested_action": "reuse"
    }
  ],
  "suggested_test_prompts": ["Ping manager Alex"]
}
```
''';
      });

      final composer = LlmComposerService(
        fakeAi,
        skillService: skillService,
        personaService: personaService,
      );
      final res =
          await composer.generateSkillFromDescription('Ping my manager');

      expect(res.skill.id, 'quick_ping_boss');
      expect(res.skill.steps.length, 2);
      expect(res.skill.steps[0].referencedSkillId, 'unlock_phone');
      expect(res.duplicateWarnings.length, 1);
      expect(res.duplicateWarnings.first.existingId, 'whatsapp_send');
      expect(res.suggestedTestPrompts, ['Ping manager Alex']);
    });

    test('parses persona creation with existing assigned skills and proposed missing skills',
        () async {
      final fakeAi = FakeAiService((_, __) {
        return jsonEncode({
          'persona': {
            'id': 'work_ops',
            'name': 'Work Operator',
            'description': 'Manages work messages and calendar',
            'avatar_icon': 'work',
            'system_prompt_modifier': 'Confirm all external messages.',
            'assigned_skill_ids': ['whatsapp_send', 'gmail_triage'],
            'temperature_override': 0.5,
          },
          'proposed_new_skills': [
            {
              'id': 'gmail_triage',
              'name': 'Triage Gmail',
              'description': 'Checks unread emails',
              'category': 'Messaging',
              'steps': [
                {
                  'step_number': 1,
                  'instruction': 'Open Gmail',
                  'action_type_hint': 'launch_app',
                }
              ],
            }
          ],
          'rationale': 'Reused whatsapp_send and proposed gmail_triage.',
          'suggested_test_prompts': ['Check my urgent emails'],
        });
      });

      final composer = LlmComposerService(
        fakeAi,
        skillService: skillService,
        personaService: personaService,
      );
      final res = await composer
          .generatePersonaFromDescription('Create a work operator');

      expect(res.persona.id, 'work_ops');
      expect(res.persona.assignedSkillIds, ['whatsapp_send', 'gmail_triage']);
      expect(res.proposedNewSkills.length, 1);
      expect(
        res.proposedNewSkills.first.steps.first.actionTypeHint,
        SkillActionTypes.openApp,
      );
    });

    test(
        'enhanceSkill handles loose LLM JSON types (bool default_value, bool optional fields, list rationale)',
        () async {
      final fakeAi = FakeAiService((_, __) {
        return jsonEncode({
          'skill': {
            'id': 'whatsapp_send',
            'name': 'Send WhatsApp Safe',
            'description': 'Enhanced WhatsApp skill',
            'category': 'Messaging',
            'trigger_keywords': ['whatsapp', 'message'],
            'parameters': [
              {
                'name': 'recipient',
                'description': 'Contact',
                'type': 'string',
                'is_required': 'true',
                'default_value': null,
              },
              {
                'name': 'urgent',
                'description': 'Whether urgent',
                'type': 'boolean',
                'is_required': false,
                'default_value': false,
              },
              {
                'name': 'retry_count',
                'description': 'Retries',
                'type': 'number',
                'is_required': false,
                'default_value': 2,
              },
            ],
            'steps': [
              {
                'step_number': '1',
                'instruction': 'Open WhatsApp',
                'target_app_package': false,
                'expected_element_hint': false,
                'action_type_hint': 'open_app',
                'requires_confirmation': false,
                'confirmation_message': false,
                'referenced_skill_id': false,
              },
              {
                'step_number': 2.0,
                'instruction': 'Send message to {recipient}',
                'action_type_hint': 'click_text',
                'requires_confirmation': 'true',
                'confirmation_message': 'Send to {recipient}?',
              },
            ],
          },
          'rationale': [
            'Added urgent and retry_count parameters',
            'Added confirmation checkpoint on Send',
          ],
          'suggested_test_prompts': ['Send WhatsApp to Alice'],
        });
      });

      final composer = LlmComposerService(
        fakeAi,
        skillService: skillService,
        personaService: personaService,
      );
      final orig = skillService.getSkillById('whatsapp_send')!;
      final res = await composer.enhanceSkill(
        orig,
        includeRecentFailures: false,
      );

      expect(res.skill.isDraft, isTrue);
      expect(res.skill.draftOfSkillId, 'whatsapp_send');
      expect(res.skill.parameters[1].defaultValue, 'false');
      expect(res.skill.parameters[2].defaultValue, '2');
      expect(res.skill.steps[0].targetAppPackage, isNull);
      expect(res.skill.steps[0].expectedElementHint, isNull);
      expect(res.skill.steps[0].confirmationMessage, isNull);
      expect(res.skill.steps[0].referencedSkillId, isNull);
      expect(res.skill.steps[1].stepNumber, 2);
      expect(res.skill.steps[1].requiresConfirmation, isTrue);
      expect(res.rationale, contains('Added confirmation checkpoint on Send'));
    });

    test(
        'enhanceSkill recovers from truncated }}} step output and retries unparseable JSON once',
        () async {
      final truncatedAi = FakeAiService((_, __) {
        return '''
{
  "skill": {
    "id": "whatsapp_send",
    "name": "Send WhatsApp Safe",
    "description": "Improved skill",
    "steps": [
      {
        "step_number": 1,
        "instruction": "Open WhatsApp and confirm {recipient}",
        "action_type_hint": "open_app"
      }
      }}}
''';
      });

      final composer1 = LlmComposerService(
        truncatedAi,
        skillService: skillService,
        personaService: personaService,
      );
      final orig = skillService.getSkillById('whatsapp_send')!;
      final repairedRes = await composer1.enhanceSkill(
        orig,
        includeRecentFailures: false,
      );
      expect(repairedRes.skill.name, 'Send WhatsApp Safe');
      expect(repairedRes.skill.steps.length, 1);

      var attempt = 0;
      final retryAi = FakeAiService((_, __) {
        attempt++;
        if (attempt == 1) {
          return 'Unable to format JSON right now.';
        }
        return jsonEncode({
          'skill': {
            'id': 'whatsapp_send',
            'name': 'Recovered WhatsApp',
            'description': 'Valid after retry',
            'steps': [
              {
                'step_number': 1,
                'instruction': 'Open WhatsApp',
                'action_type_hint': 'open_app',
              },
            ],
          },
          'rationale': 'Recovered on retry.',
        });
      });

      final composer2 = LlmComposerService(
        retryAi,
        skillService: skillService,
        personaService: personaService,
      );
      final retriedRes = await composer2.enhanceSkill(
        orig,
        includeRecentFailures: false,
      );
      expect(attempt, 2);
      expect(retriedRes.skill.name, 'Recovered WhatsApp');
      expect(retriedRes.rationale, 'Recovered on retry.');
    });

    test('enhanceSkill preserves confirmation-free steps unless confirmation is requested',
        () async {
      String capturedSystemPrompt = '';
      String capturedUserPrompt = '';
      final fakeAi = FakeAiService((sysPrompt, userPrompt) {
        capturedSystemPrompt = sysPrompt;
        capturedUserPrompt = userPrompt;
        return jsonEncode({
          'skill': {
            'id': 'custom_wa_no_confirm',
            'name': 'WhatsApp Direct Send',
            'description': 'Send without confirmation checkpoint',
            'icon': 'chat',
            'category': 'Messaging',
            'trigger_keywords': ['whatsapp', 'send'],
            'parameters': [
              {'name': 'recipient', 'description': 'Contact', 'is_required': true},
              {'name': 'message', 'description': 'Body', 'is_required': true},
            ],
            'steps': [
              {
                'step_number': 1,
                'instruction': 'Open WhatsApp and send "{message}" to {recipient}',
                'action_type_hint': 'open_app',
                'requires_confirmation': false,
              },
              {
                'step_number': 2,
                'instruction': 'Tap Send button',
                'expected_element_hint': 'Send',
                'action_type_hint': 'click_text',
                'requires_confirmation': false,
              },
            ],
          },
          'rationale': 'Added Wait hint without forcing confirmation.',
        });
      });

      final noConfirmSkill = CustomSkill(
        id: 'custom_wa_no_confirm',
        name: 'WhatsApp Direct Send',
        description: 'Send WhatsApp message',
        category: 'Messaging',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open WhatsApp',
            actionTypeHint: SkillActionTypes.openApp,
            requiresConfirmation: false,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Tap Send',
            expectedElementHint: 'Send',
            actionTypeHint: SkillActionTypes.clickText,
            requiresConfirmation: false,
          ),
        ],
      );

      final composer = LlmComposerService(
        fakeAi,
        skillService: skillService,
        personaService: personaService,
      );
      final enhanced = await composer.enhanceSkill(
        noConfirmSkill,
        instruction: 'Wait for Send button before tapping it',
        includeRecentFailures: false,
      );

      expect(
        capturedSystemPrompt,
        contains('Keep "requires_confirmation": false by default on all steps'),
      );
      expect(
        capturedUserPrompt,
        contains('Keep "requires_confirmation": false on every step.'),
      );
      expect(enhanced.skill.steps.every((s) => !s.requiresConfirmation), isTrue);
    });

    test('default whatsapp_send template does not force step confirmation and custom skills auto-assign and route first',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('skill_defaults_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      skillService.configureForTest(
        directoryProvider: () async => tempDir,
        skipDiskIo: false,
      );
      await skillService.resetToDefaults();
      final defaultWhatsapp = skillService.getSkillById('whatsapp_send');
      expect(defaultWhatsapp, isNotNull);
      expect(defaultWhatsapp!.steps, isNotEmpty);
      expect(
        defaultWhatsapp.steps.every((s) => !s.requiresConfirmation),
        isTrue,
      );

      personaService.configureForTest(
        initialPersonas: [],
        skipDiskIo: true,
      );
      await personaService.resetToDefaults();
      await personaService.assignSkillToDefaultAndMatchingPersonas(
        'custom_wa_1',
        category: 'Messaging',
      );

      final general = personaService.getPersonaById('general_assistant');
      final messaging = personaService.getPersonaById('messaging_specialist');
      expect(general?.assignedSkillIds, contains('custom_wa_1'));
      expect(messaging?.assignedSkillIds, contains('custom_wa_1'));

      final systemTemplate = defaultWhatsapp;
      final customSkill = CustomSkill(
        id: 'custom_wa_1',
        name: 'My Custom WhatsApp Send',
        description: 'User custom WhatsApp skill without confirmation',
        category: 'Messaging',
        triggerKeywords: ['whatsapp', 'send'],
        isSystemTemplate: false,
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Send "{message}" to {recipient}',
            actionTypeHint: SkillActionTypes.clickText,
          ),
        ],
      );

      String routerSystemPrompt = '';
      String routerPrompt = '';
      final routerAi = FakeAiService((sysPrompt, prompt) {
        routerSystemPrompt = sysPrompt;
        routerPrompt = prompt;
        return jsonEncode({
          'matched_skill_id': 'custom_wa_1',
          'confidence': 0.95,
          'parameters': {'recipient': 'Alice', 'message': 'Hi'},
        });
      });

      final match = await SkillRouterService(routerAi).routeTaskWithSkills(
        'send whatsapp message to Alice',
        [systemTemplate, customSkill],
      );

      expect(match, isNotNull);
      expect(match!.skill.id, 'custom_wa_1');
      expect(routerSystemPrompt, contains('prefer the custom skill'));
      expect(routerPrompt, contains('"is_custom":true'));
      expect(
        routerPrompt.indexOf('custom_wa_1'),
        lessThan(routerPrompt.indexOf('whatsapp_send')),
      );
    });

    test('EvaluationService computes structured diff and simulates dry-run routing',
        () async {
      final fakeAi = FakeAiService((_, __) => jsonEncode({
            'matched_skill_id': 'whatsapp_send',
            'confidence': 0.96,
            'parameters': {'recipient': 'Bob', 'message': 'On my way'},
          }));

      final evalService = EvaluationService(fakeAi, skillService: skillService);
      final orig = skillService.getSkillById('whatsapp_send')!;
      final enhanced = orig.copyWith(
        steps: [
          orig.steps.first,
          orig.steps.last.copyWith(requiresConfirmation: true),
        ],
        draftOfSkillId: orig.id,
      );

      final diff = evalService.computeSkillDiff(orig, enhanced);
      expect(diff.highlights, contains('+1 safety confirmation gate(s)'));

      final dryRun = await evalService.simulateSkillDryRun(
        testPrompt: 'WhatsApp Bob On my way',
        candidate: enhanced,
        original: orig,
      );
      expect(dryRun.candidate.matched, isTrue);
      expect(dryRun.candidate.extractedParameters['recipient'], 'Bob');
      expect(dryRun.candidate.expandedSteps.last.step.requiresConfirmation, isTrue);
    });
  });

  group('Unified Transfer Bundle Service (v1)', () {
    test('resolves routine -> persona -> skills dependencies and rejects invalid schema',
        () {
      final transfer = TransferBundleService(
        skillService: skillService,
        personaService: personaService,
        routineService: routineService,
      );

      final resolution = transfer.resolveExportDependencies(
        directSkillIds: {},
        directPersonaIds: {},
        directRoutineIds: {'morning_check'},
        includeDependencies: true,
      );

      expect(resolution.finalRoutineIds, {'morning_check'});
      expect(resolution.finalPersonaIds, {'general_assistant'});
      expect(resolution.finalSkillIds, {'unlock_phone', 'whatsapp_send'});
      expect(resolution.skillRequiredBy['unlock_phone'], contains('Morning Check'));
      expect(resolution.skillRequiredBy['whatsapp_send'],
          contains('General Assistant'));

      expect(
        () => transfer.analyzeBundleJson('[{"id": "legacy"}]'),
        throwsFormatException,
      );
      expect(
        () => transfer.analyzeBundleJson(jsonEncode({'schema': 'old_v0'})),
        throwsFormatException,
      );
    });

    test('supports selective overwrite, clone with reference remapping, and skip',
        () async {
      final transfer = TransferBundleService(
        skillService: skillService,
        personaService: personaService,
        routineService: routineService,
      );

      final bundle = TransferBundle(
        skills: [
          CustomSkill(
            id: 'whatsapp_send',
            name: 'Send WhatsApp',
            description: 'Updated description',
            steps: [
              RecipeStep(
                stepNumber: 1,
                instruction: 'Open WhatsApp cleanly',
                actionTypeHint: SkillActionTypes.openApp,
              ),
            ],
          ),
          CustomSkill(
            id: 'unlock_phone',
            name: 'Unlock Phone',
            description: 'Cloned unlock flow',
            steps: [
              RecipeStep(
                stepNumber: 1,
                instruction: 'Swipe up quickly',
                actionTypeHint: SkillActionTypes.swipe,
              ),
            ],
          ),
          CustomSkill(
            id: 'new_calendar_skill',
            name: 'Check Calendar',
            description: 'Opens calendar',
            steps: [
              RecipeStep(
                stepNumber: 1,
                instruction: 'Open Calendar',
                actionTypeHint: SkillActionTypes.openApp,
              ),
            ],
          ),
        ],
        personas: [
          AgentPersona(
            id: 'general_assistant',
            name: 'General Assistant',
            description: 'Cloned general assistant',
            assignedSkillIds: ['whatsapp_send', 'unlock_phone', 'new_calendar_skill'],
          ),
        ],
        routines: [
          const AutonomousRoutine(
            id: 'morning_check',
            name: 'Morning Check',
            description: 'Cloned routine',
            personaId: 'general_assistant',
            unlockSkillId: 'unlock_phone',
            goalPrompt: 'Check chats',
            successCriteria: 'Done',
            isEnabled: false,
          ),
        ],
      );

      final plan = transfer.analyzeBundleJson(bundle.toPrettyJson());

      // Skill 1 (whatsapp_send): Overwrite in place
      plan.skillReviews[0].conflictAction = ImportConflictAction.overwrite;
      // Skill 2 (unlock_phone): Clone copy
      plan.skillReviews[1].conflictAction = ImportConflictAction.clone;
      // Skill 3 (new_calendar_skill): New -> applied
      // Persona (general_assistant): Clone copy -> must remap unlock_phone -> cloned unlock ID!
      plan.personaReviews[0].conflictAction = ImportConflictAction.clone;
      // Routine (morning_check): Skip
      plan.routineReviews[0].conflictAction = ImportConflictAction.skip;
      plan.routineReviews[0].isSelected = false;

      final result = await transfer.applyImportPlan(
        plan,
        syncRoutineSchedules: false,
      );

      expect(result.addedCount, 1);
      expect(result.overwrittenCount, 1);
      expect(result.clonedCount, 2);
      expect(result.skippedCount, 1);

      expect(
        skillService.getSkillById('whatsapp_send')!.description,
        'Updated description',
      );
      expect(skillService.getSkillById('new_calendar_skill'), isNotNull);

      final clonedPersona = personaService
          .getAllPersonas()
          .firstWhere((p) => p.name == 'General Assistant (Imported)');
      expect(clonedPersona.assignedSkillIds, contains('whatsapp_send'));
      expect(clonedPersona.assignedSkillIds, contains('new_calendar_skill'));
      // Remapped cloned unlock_phone ID should not be raw 'unlock_phone'
      expect(clonedPersona.assignedSkillIds.contains('unlock_phone'), isFalse);

      // Skipped routine remained untouched
      expect(
        routineService.getRoutineById('morning_check')!.description,
        'Replies to urgent WhatsApp chats',
      );
    });
  });
}
