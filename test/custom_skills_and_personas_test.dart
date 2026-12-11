import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/services/skill_router_service.dart';

void main() {
  group('CustomSkill & RecipeStep Models', () {
    test(
        'serializes and deserializes CustomSkill with parameters, composable steps, and draft/rollback metadata',
        () {
      final skill = CustomSkill(
        id: 'test_skill_1',
        name: 'Send Telegram Alert',
        description: 'Sends an alert to a Telegram channel',
        category: 'Messaging',
        icon: 'chat',
        triggerKeywords: ['alert', 'notify', 'telegram'],
        parameters: [
          SkillParameter(
            name: 'chat_id',
            description: 'Target chat identifier',
            type: 'string',
            isRequired: true,
          ),
          SkillParameter(
            name: 'priority',
            description: 'Alert priority level',
            type: 'number',
            isRequired: false,
            defaultValue: '1',
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open Telegram and locate chat {chat_id}',
            actionTypeHint: 'open_app',
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Type priority {priority} alert and send',
            actionTypeHint: SkillActionTypes.useSkill,
            referencedSkillId: 'whatsapp_send',
            parameterMappings: const {'recipient': '{chat_id}'},
            requiresConfirmation: true,
            confirmationMessage: 'Send priority {priority} alert to {chat_id}?',
          ),
        ],
        draftOfSkillId: 'orig_skill',
        enhancementRationale: 'Added confirmation gate and sub-skill reuse.',
        previousVersionSnapshot: const {'id': 'orig_skill', 'name': 'Old'},
      );

      final jsonMap = skill.toJson();
      final roundtrip = CustomSkill.fromJson(jsonMap);

      expect(roundtrip.id, 'test_skill_1');
      expect(roundtrip.name, 'Send Telegram Alert');
      expect(roundtrip.category, 'Messaging');
      expect(roundtrip.parameters.length, 2);
      expect(roundtrip.parameters[0].name, 'chat_id');
      expect(roundtrip.parameters[1].defaultValue, '1');
      expect(roundtrip.steps.length, 2);
      expect(roundtrip.steps[1].requiresConfirmation, isTrue);
      expect(roundtrip.steps[1].referencedSkillId, 'whatsapp_send');
      expect(roundtrip.steps[1].parameterMappings['recipient'], '{chat_id}');
      expect(roundtrip.isDraft, isTrue);
      expect(roundtrip.draftOfSkillId, 'orig_skill');
      expect(roundtrip.hasRollback, isTrue);

      final strippedJson = skill.toJson(includeSnapshot: false);
      expect(strippedJson.containsKey('previous_version_snapshot'), isFalse);
    });

    test('SkillActionTypes normalizes legacy editor aliases to canonical actions',
        () {
      expect(SkillActionTypes.normalize('launch_app'), SkillActionTypes.openApp);
      expect(SkillActionTypes.normalize('tap_element'), SkillActionTypes.clickText);
      expect(SkillActionTypes.normalize('click'), SkillActionTypes.clickText);
      expect(SkillActionTypes.normalize('tap_coordinate'), SkillActionTypes.clickAt);
      expect(SkillActionTypes.normalize('input_text'), SkillActionTypes.typeText);
      expect(SkillActionTypes.normalize('press_key'), SkillActionTypes.pressEnter);
      expect(SkillActionTypes.normalize('sub_skill'), SkillActionTypes.useSkill);
      expect(SkillActionTypes.normalize('unknown_action'), SkillActionTypes.custom);
      expect(SkillActionTypes.normalize(''), isNull);

      // Hardware, file system, and origin delivery aliases/labels
      expect(SkillActionTypes.normalize('take_picture'), SkillActionTypes.takePhoto);
      expect(SkillActionTypes.normalize('capture_photo'), SkillActionTypes.takePhoto);
      expect(SkillActionTypes.normalize('camera'), SkillActionTypes.takePhoto);
      expect(SkillActionTypes.normalize('flashlight'), SkillActionTypes.toggleFlashlight);
      expect(SkillActionTypes.normalize('torch'), SkillActionTypes.toggleFlashlight);
      expect(SkillActionTypes.normalize('device_status'), SkillActionTypes.getDeviceStatus);
      expect(SkillActionTypes.normalize('battery'), SkillActionTypes.getDeviceStatus);
      expect(SkillActionTypes.normalize('location'), SkillActionTypes.getLocation);
      expect(SkillActionTypes.normalize('send_media'), SkillActionTypes.deliverMedia);
      expect(SkillActionTypes.normalize('send_file'), SkillActionTypes.deliverMedia);
      expect(SkillActionTypes.normalize('share_media'), SkillActionTypes.deliverMedia);
      expect(SkillActionTypes.normalize('search_contacts'), SkillActionTypes.searchContact);

      expect(SkillActionTypes.label(SkillActionTypes.takePhoto), 'Take Photo');
      expect(SkillActionTypes.label(SkillActionTypes.deliverMedia), 'Deliver Media');
      expect(SkillActionTypes.label(SkillActionTypes.writeFile), 'Write File');
    });

    test('SkillMatchResult accurately replaces parameters in recipe templates',
        () {
      final skill = CustomSkill(
        id: 'mock_pay',
        name: 'Mock Payment',
        description: 'Transfers money',
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Transfer \${amount} to {recipient}',
            requiresConfirmation: true,
            confirmationMessage: 'Confirm sending \${amount} to {recipient}?',
          ),
        ],
      );

      final matchResult = SkillMatchResult(
        skill: skill,
        extractedParameters: {
          'amount': '50',
          'recipient': 'Alice',
        },
        confidence: 0.98,
      );

      final step = skill.steps.first;
      final substitutedInstruction =
          matchResult.applyParameters(step.instruction);
      final substitutedConfirmation =
          matchResult.applyParameters(step.confirmationMessage!);

      expect(substitutedInstruction, 'Transfer \$50 to Alice');
      expect(substitutedConfirmation, 'Confirm sending \$50 to Alice?');
    });
  });

  group('AgentPersona Model & Scoping', () {
    test('creates persona with scoped skill IDs, draft/rollback fields, and serialization',
        () {
      final persona = AgentPersona(
        id: 'finance_agent',
        name: 'Finance Agent',
        description: 'Handles banking and payment apps',
        avatarIcon: 'account_balance',
        systemPromptModifier: 'Always verify transfer amounts carefully.',
        assignedSkillIds: ['revolut_pay', 'paypal_send'],
        isDefault: false,
        temperatureOverride: 0.3,
        draftOfPersonaId: 'base_finance',
        enhancementRationale: 'Lowered temperature for deterministic payments.',
      );

      final jsonMap = persona.toJson();
      final roundtrip = AgentPersona.fromJson(jsonMap);

      expect(roundtrip.id, 'finance_agent');
      expect(roundtrip.name, 'Finance Agent');
      expect(roundtrip.assignedSkillIds, ['revolut_pay', 'paypal_send']);
      expect(roundtrip.systemPromptModifier, contains('verify transfer amounts'));
      expect(roundtrip.temperatureOverride, 0.3);
      expect(roundtrip.isDraft, isTrue);
      expect(roundtrip.draftOfPersonaId, 'base_finance');
    });

    test('AgentPersona copyWith updates and clears fields immutably', () {
      final persona = AgentPersona(
        id: 'p1',
        name: 'Persona One',
        description: 'First version',
        assignedSkillIds: ['s1'],
        draftOfPersonaId: 'orig_p1',
      );

      final updated = persona.copyWith(
        name: 'Persona One Updated',
        assignedSkillIds: ['s1', 's2'],
        clearDraftOfPersonaId: true,
      );

      expect(updated.id, 'p1');
      expect(updated.name, 'Persona One Updated');
      expect(updated.assignedSkillIds, ['s1', 's2']);
      expect(updated.isDraft, isFalse);
      expect(persona.name, 'Persona One'); // Original untouched
      expect(persona.isDraft, isTrue);
    });
  });
}
