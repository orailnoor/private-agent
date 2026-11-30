import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/agent_persona.dart';
import 'package:private_agent/models/custom_skill.dart';
import 'package:private_agent/models/persona_memory.dart';
import 'package:private_agent/models/transfer_bundle.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/custom_skill_service.dart';
import 'package:private_agent/services/evaluation_service.dart';
import 'package:private_agent/services/persona_memory_service.dart';
import 'package:private_agent/services/persona_service.dart';
import 'package:private_agent/services/routine_service.dart';
import 'package:private_agent/services/transfer_bundle_service.dart';

class _FakeAiService extends AiService {
  final String Function(String systemPrompt, String prompt) responder;
  final bool configured;
  int callCount = 0;

  _FakeAiService(this.responder, {this.configured = true});

  @override
  bool get isConfigured => configured;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    callCount++;
    return AiResponse(responder(systemPrompt, prompt), 150);
  }
}

void main() {
  late PersonaMemoryService memoryService;
  late PersonaService personaService;
  late CustomSkillService skillService;
  late RoutineService routineService;
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('persona_memory_test_');
    memoryService = PersonaMemoryService();
    personaService = PersonaService();
    skillService = CustomSkillService();
    routineService = RoutineService();

    memoryService.configureForTest(
      directoryProvider: () async => tempDir,
      skipDiskIo: false,
    );

    skillService.configureForTest(
      initialSkills: [
        CustomSkill(
          id: 'whatsapp_send',
          name: 'Send WhatsApp',
          description: 'Sends WhatsApp replies',
        ),
      ],
      skipDiskIo: true,
    );

    personaService.configureForTest(
      initialPersonas: [
        AgentPersona(
          id: 'biz_responder',
          name: 'Business Responder',
          description: 'Handles client inquiries on WhatsApp',
          systemPromptModifier: 'Be polite and accurate.',
          assignedSkillIds: ['whatsapp_send'],
          isDefault: true,
        ),
        AgentPersona(
          id: 'temp_persona',
          name: 'Temp Persona',
          description: 'Disposable persona for deletion testing',
        ),
      ],
      activePersonaId: 'biz_responder',
      directoryProvider: () async => tempDir,
      skipDiskIo: true,
    );

    routineService.configureForTest(
      initialRoutines: const [],
      skipDiskIo: true,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('PersonaMemoryConfig & Memory Models', () {
    test('AgentPersona defaults memoryConfig cleanly when missing and clamps bounds',
        () {
      final legacy = AgentPersona.fromJson({
        'id': 'legacy_1',
        'name': 'Legacy Persona',
        'description': 'No memory_config key',
      });
      expect(legacy.memoryConfig.enabled, isTrue);
      expect(legacy.memoryConfig.maxPromptChars, 2400);
      expect(legacy.memoryConfig.condenseThreshold, 15);

      final clamped = AgentPersona.fromJson({
        'id': 'clamped_1',
        'name': 'Clamped Persona',
        'memory_config': {
          'enabled': 'false',
          'max_prompt_chars': 50,
          'max_core_facts': 999,
          'max_entity_profiles': -5,
          'max_episodes': 2,
          'condense_threshold': 1,
        },
      });
      expect(clamped.memoryConfig.enabled, isFalse);
      expect(clamped.memoryConfig.maxPromptChars, 400);
      expect(clamped.memoryConfig.maxCoreFacts, 100);
      expect(clamped.memoryConfig.maxEntityProfiles, 5);
      expect(clamped.memoryConfig.maxEpisodes, 5);
      expect(clamped.memoryConfig.condenseThreshold, 3);
    });

    test('PersonaMemoryState serializes and roundtrips all 3 tiers cleanly', () {
      final state = PersonaMemoryState(
        personaId: 'biz_responder',
        coreFacts: [
          PersonaCoreFact(
            id: 'f1',
            fact: 'Standard consultation rate is \$120/hr.',
            category: 'rule',
            isPinned: true,
            importance: 5,
            source: 'manual',
          ),
        ],
        entityProfiles: [
          PersonaEntityProfile(
            id: 'e1',
            name: 'Alice Johnson',
            aliases: ['Alice', '+15550101'],
            channel: 'whatsapp',
            preferences: 'Prefers concise bullet quotes',
            summary: 'Interested in brand redesign',
            isPinned: true,
            interactionCount: 3,
          ),
        ],
        episodes: [
          PersonaEpisode(
            id: 'ep1',
            source: 'routine',
            goalOrQuery: 'Check WhatsApp unread messages',
            entities: ['Alice Johnson'],
            summary: 'Quoted \$350 for logo design to Alice.',
            replySnippet: 'Hi Alice, our logo package is \$350 with 5-day delivery.',
            outcome: 'success',
          ),
        ],
        totalExecutionsRecorded: 3,
      );

      final decoded = PersonaMemoryState.fromJson(
        jsonDecode(jsonEncode(state.toJson())) as Map<String, dynamic>,
      );

      expect(decoded.personaId, 'biz_responder');
      expect(decoded.coreFacts.length, 1);
      expect(decoded.coreFacts.first.isPinned, isTrue);
      expect(decoded.coreFacts.first.importance, 5);
      expect(decoded.entityProfiles.length, 1);
      expect(decoded.entityProfiles.first.aliases, contains('+15550101'));
      expect(decoded.episodes.length, 1);
      expect(decoded.episodes.first.source, 'routine');
      expect(decoded.totalExecutionsRecorded, 3);
    });
  });

  group('Disk Persistence, Cross-Isolate Safety & Budgeted Retrieval', () {
    test('persists memory atomically and reloads when file mtime advances externally',
        () async {
      final initial = PersonaMemoryState(
        personaId: 'biz_responder',
        coreFacts: [
          PersonaCoreFact(id: 'f1', fact: 'Business hours are 9am-6pm.'),
        ],
      );
      await memoryService.replaceMemory(initial);

      final loaded = await memoryService.loadMemory('biz_responder');
      expect(loaded.coreFacts.length, 1);
      expect(loaded.coreFacts.first.fact, contains('9am-6pm'));

      // Simulate external write from overlay isolate
      await Future.delayed(const Duration(milliseconds: 20));
      final memFile = File('${tempDir.path}/persona_memories/biz_responder.json');
      expect(await memFile.exists(), isTrue);
      final external = initial.copyWith(
        coreFacts: [
          ...initial.coreFacts,
          PersonaCoreFact(id: 'f2', fact: 'Written from overlay isolate'),
        ],
      );
      await memFile.writeAsString(jsonEncode(external.toJson()), flush: true);
      // Ensure mtime strictly advances even on coarse filesystems
      final newMtime = DateTime.now().add(const Duration(seconds: 2));
      await memFile.setLastModified(newMtime);

      final reloaded = await memoryService.loadMemory('biz_responder');
      expect(reloaded.coreFacts.length, 2);
      expect(
        reloaded.coreFacts.any((f) => f.fact.contains('overlay isolate')),
        isTrue,
      );
    });

    test('surfaces contact profile when name appears only on live screen dump and honors maxPromptChars',
        () {
      final persona = AgentPersona(
        id: 'biz_responder',
        name: 'Business Responder',
        description: 'Client replies',
        memoryConfig: const PersonaMemoryConfig(
          enabled: true,
          maxPromptChars: 650,
        ),
      );

      final state = PersonaMemoryState(
        personaId: 'biz_responder',
        coreFacts: [
          PersonaCoreFact(
            id: 'f_pin',
            fact: 'Always offer a 15-min discovery call for enterprise inquiries.',
            isPinned: true,
            importance: 5,
          ),
          ...List.generate(
            12,
            (i) => PersonaCoreFact(
              id: 'f_$i',
              fact: 'Auxiliary policy detail number $i for general business workflows and invoicing.',
              importance: 2,
            ),
          ),
        ],
        entityProfiles: [
          PersonaEntityProfile(
            id: 'e_bob',
            name: 'Bob Miller',
            channel: 'whatsapp',
            preferences: 'Wants direct pricing without fluff',
            summary: 'Asked for mobile app quote last week.',
            lastInteractionAt: DateTime.now().subtract(const Duration(days: 5)),
          ),
          PersonaEntityProfile(
            id: 'e_alice',
            name: 'Alice Vance',
            aliases: ['Alice V'],
            channel: 'whatsapp',
            preferences: 'Prefers warm tone and 48h turnaround options',
            summary: 'Previously quoted \$350 for branding package.',
            lastInteractionAt: DateTime.now().subtract(const Duration(days: 10)),
          ),
        ],
        episodes: [
          PersonaEpisode(
            id: 'ep_alice',
            source: 'routine',
            goalOrQuery: 'Check unread WhatsApp',
            entities: ['Alice Vance'],
            summary: 'Sent Alice Vance the \$350 branding quote.',
            replySnippet: 'We can do \$350 with 5-day delivery.',
          ),
        ],
      );

      final block = memoryService.buildPromptContextFromState(
        persona,
        state,
        queryText: 'Check unread WhatsApp messages and reply',
        screenContent: 'WhatsApp\nUnread: Alice Vance - "Can we do rush 48h delivery?"',
      );

      expect(block.length, lessThanOrEqualTo(650));
      expect(block, contains('discovery call')); // pinned core fact
      expect(block, contains('Alice Vance')); // matched from live screen dump!
      expect(block, contains('48h turnaround'));

      final disabledBlock = memoryService.buildPromptContextFromState(
        persona.copyWith(
          memoryConfig: const PersonaMemoryConfig(enabled: false),
        ),
        state,
        queryText: 'Check WhatsApp',
      );
      expect(disabledBlock, isEmpty);
    });
  });

  group('Selective Reflection, Periodic Condensation & Guardrails', () {
    test('skips trivial chat and no-op routine runs without calling LLM', () async {
      final fakeAi = _FakeAiService((_, __) => '{}');
      final persona = personaService.getActivePersona();

      await memoryService.recordExecution(
        persona: persona,
        aiService: fakeAi,
        source: 'chat',
        goalOrQuery: 'thanks',
        outcome: 'info',
        finalReply: 'You are welcome!',
      );
      await memoryService.recordExecution(
        persona: persona,
        aiService: fakeAi,
        source: 'routine',
        goalOrQuery: 'Check WhatsApp unread messages',
        outcome: 'success',
        finalReply: 'No unread messages found.',
        observations: const [],
      );

      expect(fakeAi.callCount, 0);
      final loaded = await memoryService.loadMemory(persona.id);
      expect(loaded.isEmpty, isTrue);
    });

    test('learns core facts, contact profile, and episode from buffered observations and triggers auto-condensation',
        () async {
      final persona = AgentPersona(
        id: 'biz_responder',
        name: 'Business Responder',
        description: 'Handles client replies',
        memoryConfig: const PersonaMemoryConfig(
          enabled: true,
          maxCoreFacts: 5,
          maxEntityProfiles: 10,
          maxEpisodes: 6,
          condenseThreshold: 3,
        ),
      );

      // Seed existing pinned fact + 2 uncondensed episodes so the 3rd triggers auto-condensation
      await memoryService.replaceMemory(
        PersonaMemoryState(
          personaId: persona.id,
          coreFacts: [
            PersonaCoreFact(
              id: 'pinned_1',
              fact: 'Never commit to weekend deliveries.',
              isPinned: true,
              importance: 5,
            ),
            PersonaCoreFact(
              id: 'old_fact',
              fact: 'Standard logo fee is \$300.',
              isPinned: false,
              importance: 3,
            ),
          ],
          episodes: [
            PersonaEpisode(
              id: 'ep_old_1',
              source: 'routine',
              goalOrQuery: 'WhatsApp check',
              summary: 'Replied to Mark about availability.',
              timestamp: DateTime.now().subtract(const Duration(hours: 12)),
            ),
            PersonaEpisode(
              id: 'ep_old_2',
              source: 'routine',
              goalOrQuery: 'WhatsApp check',
              summary: 'Sent brochure link to Priya.',
              timestamp: DateTime.now().subtract(const Duration(hours: 6)),
            ),
          ],
        ),
      );

      final fakeAi = _FakeAiService((systemPrompt, _) {
        if (systemPrompt.contains('Persona Memory Extractor')) {
          return jsonEncode({
            'should_remember': true,
            'episode': {
              'summary': 'Replied to Alice on WhatsApp with updated \$350 logo quote.',
              'entities': ['Alice'],
              'reply_snippet': 'Hi Alice, our logo package is \$350.',
            },
            'entity_updates': [
              {
                'name': 'Alice',
                'aliases': ['Alice J'],
                'channel': 'whatsapp',
                'preferences': 'Prefers clear fixed-price quotes',
                'summary': 'Quoted \$350 for logo design.',
              },
            ],
            'fact_updates': [
              {
                'fact': 'Standard logo fee is \$350.',
                'category': 'rule',
                'importance': 4,
                'replaces_fact_text': 'Standard logo fee is \$300.',
              },
            ],
          });
        }
        // Condensation call
        return jsonEncode({
          'consolidated_core_facts': [
            {
              'fact': 'Standard logo fee is \$350; send brochure links for early leads.',
              'category': 'rule',
              'importance': 4,
            },
          ],
          'entity_updates': [],
        });
      });

      await memoryService.recordExecution(
        persona: persona,
        aiService: fakeAi,
        source: 'routine',
        goalOrQuery: 'Check WhatsApp unread business queries',
        outcome: 'success',
        finalReply: 'Done.',
        observations: [
          {
            'step': 1,
            'action': 'click_text',
            'params': {'text': 'Alice'},
            'reasoning': 'Open unread chat from Alice',
            'success': true,
            'screen_excerpt': 'Alice: What is your current logo price?',
          },
          {
            'step': 2,
            'action': 'type_text',
            'params': {'text': 'Hi Alice, our logo package is \$350.'},
            'reasoning': 'Reply with current pricing',
            'success': true,
            'screen_excerpt': 'Type a message',
          },
        ],
      );

      // Should have called Extractor AND Consolidator (3 uncondensed >= threshold 3)
      expect(fakeAi.callCount, 2);

      final finalMem = await memoryService.loadMemory(persona.id);
      // Pinned fact preserved verbatim
      expect(
        finalMem.coreFacts.any(
          (f) => f.isPinned && f.fact == 'Never commit to weekend deliveries.',
        ),
        isTrue,
      );
      // Consolidated non-pinned fact updated
      expect(
        finalMem.coreFacts.any((f) => f.fact.contains('\$350')),
        isTrue,
      );
      // Contact profile learned
      expect(finalMem.entityProfiles.length, 1);
      expect(finalMem.entityProfiles.first.name, 'Alice');
      expect(finalMem.entityProfiles.first.channel, 'whatsapp');
      // Condensation happened & marked older episodes condensed
      expect(finalMem.lastCondensedAt, isNotNull);
      expect(finalMem.episodes.any((e) => e.isCondensed), isTrue);
    });

    test('deterministic fallback enforces caps when offline without losing pinned facts',
        () async {
      final offlineAi = _FakeAiService((_, __) => '', configured: false);
      final persona = AgentPersona(
        id: 'biz_responder',
        name: 'Business Responder',
        description: 'Offline test',
        memoryConfig: const PersonaMemoryConfig(
          enabled: true,
          maxCoreFacts: 5,
          maxEntityProfiles: 5,
          maxEpisodes: 5,
          condenseThreshold: 3,
        ),
      );

      await memoryService.replaceMemory(
        PersonaMemoryState(
          personaId: persona.id,
          coreFacts: [
            PersonaCoreFact(
              id: 'pin1',
              fact: 'Pinned VIP rule',
              isPinned: true,
              importance: 1,
            ),
            ...List.generate(
              8,
              (i) => PersonaCoreFact(
                id: 'f$i',
                fact: 'Learned fact $i',
                importance: 2,
              ),
            ),
          ],
          episodes: List.generate(
            8,
            (i) => PersonaEpisode(
              id: 'ep$i',
              source: 'task',
              goalOrQuery: 'Task $i',
              summary: 'Summary $i',
            ),
          ),
        ),
      );

      final result = await memoryService.condenseMemory(
        persona: persona,
        aiService: offlineAi,
        force: true,
      );

      expect(result.usedLlm, isFalse);
      final after = await memoryService.loadMemory(persona.id);
      expect(after.coreFacts.length, 5);
      expect(after.episodes.length, 5);
      expect(after.coreFacts.any((f) => f.id == 'pin1'), isTrue);
    });

    test('PersonaService.deletePersona removes deleted persona memory file',
        () async {
      await memoryService.replaceMemory(
        PersonaMemoryState(
          personaId: 'temp_persona',
          coreFacts: [PersonaCoreFact(id: 'f1', fact: 'Temp fact')],
        ),
      );
      final memFile = File('${tempDir.path}/persona_memories/temp_persona.json');
      expect(await memFile.exists(), isTrue);

      await personaService.deletePersona('temp_persona');
      expect(await memFile.exists(), isFalse);
    });
  });

  group('TransferBundle Memory Export & Import Replication', () {
    test('backward-compatible with v1 bundles lacking persona_memories', () {
      final legacyBundleJson = jsonEncode({
        'schema': TransferBundle.currentSchema,
        'exported_at': DateTime.now().toIso8601String(),
        'app_version': '1.0.7',
        'skills': [],
        'personas': [
          {
            'id': 'p_old',
            'name': 'Old Persona',
            'description': 'Legacy bundle persona',
          }
        ],
        'routines': [],
      });

      final parsed = TransferBundle.fromJson(
        jsonDecode(legacyBundleJson) as Map<String, dynamic>,
      );
      expect(parsed.personas.length, 1);
      expect(parsed.personaMemories, isEmpty);
    });

    test('exports memory when enabled and handles Clone vs Overwrite (Replace & Merge) on import',
        () async {
      final localMem = PersonaMemoryState(
        personaId: 'biz_responder',
        coreFacts: [
          PersonaCoreFact(
            id: 'local_f1',
            fact: 'Local-only fact: office closed Fridays.',
            isPinned: true,
          ),
        ],
        entityProfiles: [
          PersonaEntityProfile(
            id: 'local_e1',
            name: 'Local Client',
            summary: 'Existing local contact',
          ),
        ],
      );
      await memoryService.replaceMemory(localMem);

      final transfer = TransferBundleService(
        skillService: skillService,
        personaService: personaService,
        routineService: routineService,
        memoryService: memoryService,
      );

      final resolution = transfer.resolveExportDependencies(
        directSkillIds: {},
        directPersonaIds: {'biz_responder'},
        directRoutineIds: {},
        includeDependencies: true,
      );

      // Export WITH memory
      final bundleWithMem = await transfer.buildBundleAsync(
        resolution,
        includePersonaMemories: true,
      );
      expect(bundleWithMem.personaMemories.containsKey('biz_responder'), isTrue);

      // Export WITHOUT memory (clean template share)
      final bundleClean = await transfer.buildBundleAsync(
        resolution,
        includePersonaMemories: false,
      );
      expect(bundleClean.personaMemories, isEmpty);

      // Build incoming bundle with distinct remote memory state
      final incomingBundle = TransferBundle(
        personas: [
          AgentPersona(
            id: 'biz_responder',
            name: 'Business Responder',
            description: 'Replicated from device A',
            assignedSkillIds: ['whatsapp_send'],
          ),
        ],
        personaMemories: {
          'biz_responder': PersonaMemoryState(
            personaId: 'biz_responder',
            coreFacts: [
              PersonaCoreFact(
                id: 'remote_f1',
                fact: 'Remote fact: standard retainer is \$1500/mo.',
              ),
            ],
            entityProfiles: [
              PersonaEntityProfile(
                id: 'remote_e1',
                name: 'Remote VIP',
                summary: 'Prefers weekly check-ins',
              ),
            ],
            episodes: [
              PersonaEpisode(
                id: 'remote_ep1',
                source: 'telegram',
                goalOrQuery: 'Send retainer details',
                summary: 'Sent retainer details to Remote VIP',
              ),
            ],
          ),
        },
      );

      // 1. Test CLONE remaps memory to cloned persona ID without touching local memory
      final clonePlan = transfer.analyzeBundleJson(incomingBundle.toPrettyJson());
      expect(clonePlan.personaReviews.first.subtitle, contains('Mem: 1F/1C/1E'));
      clonePlan.personaReviews.first.conflictAction = ImportConflictAction.clone;

      await transfer.applyImportPlan(clonePlan, syncRoutineSchedules: false);

      final clonedPersona = personaService
          .getAllPersonas()
          .firstWhere((p) => p.name == 'Business Responder (Imported)');
      final clonedMem = await memoryService.loadMemory(clonedPersona.id);
      expect(
        clonedMem.coreFacts.any((f) => f.fact.contains('retainer is \$1500/mo')),
        isTrue,
      );
      final untouchedLocal = await memoryService.loadMemory('biz_responder');
      expect(
        untouchedLocal.coreFacts.any((f) => f.fact.contains('closed Fridays')),
        isTrue,
      );
      expect(
        untouchedLocal.coreFacts.any((f) => f.fact.contains('retainer')),
        isFalse,
      );

      // 2. Test OVERWRITE in MERGE mode preserves local + adds incoming
      final mergePlan = transfer.analyzeBundleJson(incomingBundle.toPrettyJson());
      mergePlan.overwriteReplacesMemory = false;
      mergePlan.personaReviews.first.conflictAction =
          ImportConflictAction.overwrite;
      await transfer.applyImportPlan(mergePlan, syncRoutineSchedules: false);

      final mergedLocal = await memoryService.loadMemory('biz_responder');
      expect(
        mergedLocal.coreFacts.any((f) => f.fact.contains('closed Fridays')),
        isTrue,
      );
      expect(
        mergedLocal.coreFacts.any((f) => f.fact.contains('retainer is \$1500/mo')),
        isTrue,
      );
      expect(mergedLocal.entityProfiles.length, 2);

      // 3. Test OVERWRITE in REPLACE mode replaces local memory for exact replication
      final replacePlan = transfer.analyzeBundleJson(incomingBundle.toPrettyJson());
      replacePlan.overwriteReplacesMemory = true;
      replacePlan.personaReviews.first.conflictAction =
          ImportConflictAction.overwrite;
      await transfer.applyImportPlan(replacePlan, syncRoutineSchedules: false);

      final replacedLocal = await memoryService.loadMemory('biz_responder');
      expect(replacedLocal.coreFacts.length, 1);
      expect(
        replacedLocal.coreFacts.first.fact,
        contains('retainer is \$1500/mo'),
      );
      expect(replacedLocal.entityProfiles.length, 1);
      expect(replacedLocal.entityProfiles.first.name, 'Remote VIP');
    });
  });

  group('EvaluationService Read-Only Memory Diff & Preview', () {
    test('computePersonaDiff detects memory guardrail changes and simulation stays read-only',
        () async {
      await memoryService.replaceMemory(
        PersonaMemoryState(
          personaId: 'biz_responder',
          coreFacts: [
            PersonaCoreFact(
              id: 'f1',
              fact: 'Standard SLA is 24 hours.',
              isPinned: true,
            ),
          ],
        ),
      );

      final orig = personaService.getPersonaById('biz_responder')!;
      final cand = orig.copyWith(
        draftOfPersonaId: orig.id,
        memoryConfig: orig.memoryConfig.copyWith(maxPromptChars: 3200),
      );

      String? capturedSysPrompt;
      final fakeAi = _FakeAiService((sysPrompt, _) {
        if (sysPrompt.contains('acting as the')) {
          capturedSysPrompt = sysPrompt;
          return 'I will inform the client of our 24-hour SLA.';
        }
        return jsonEncode({'matched_skill_id': null});
      });

      final evalService = EvaluationService(
        fakeAi,
        skillService: skillService,
        memoryService: memoryService,
      );

      final diff = evalService.computePersonaDiff(orig, cand);
      expect(diff.highlights, contains('Memory guardrails updated'));

      final sim = await evalService.simulatePersonaDryRun(
        testPrompt: 'What is our SLA?',
        candidate: cand,
        original: orig,
      );
      expect(capturedSysPrompt, contains('24 hours'));
      expect(sim.candidate.responsePreview, contains('24-hour SLA'));

      // Verify simulation did not mutate memory episodes
      final memAfter = await memoryService.loadMemory('biz_responder');
      expect(memAfter.episodes, isEmpty);
    });
  });
}
