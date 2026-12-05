import '../models/agent_persona.dart';
import '../models/custom_skill.dart';
import 'ai_service.dart';
import 'custom_skill_service.dart';
import 'persona_memory_service.dart';
import 'skill_router_service.dart';

class DiffFieldItem {
  final String label;
  final String before;
  final String after;
  final bool isChanged;

  const DiffFieldItem({
    required this.label,
    required this.before,
    required this.after,
    required this.isChanged,
  });
}

class DiffEntryItem {
  final String title;
  final String status; // 'added' | 'removed' | 'modified' | 'unchanged'
  final String? beforeText;
  final String? afterText;
  final String? badge;

  const DiffEntryItem({
    required this.title,
    required this.status,
    this.beforeText,
    this.afterText,
    this.badge,
  });
}

class EvaluationDiffResult {
  final List<DiffFieldItem> fields;
  final List<DiffEntryItem> secondaryItems; // Parameters or Assigned Skills
  final List<DiffEntryItem> steps; // RecipeSteps (skills only)
  final List<String> highlights;

  const EvaluationDiffResult({
    required this.fields,
    this.secondaryItems = const [],
    this.steps = const [],
    this.highlights = const [],
  });
}

class SkillSimulationSnapshot {
  final CustomSkill skill;
  final bool matched;
  final double confidence;
  final String matchSource;
  final Map<String, String> extractedParameters;
  final List<ResolvedRecipeStep> expandedSteps;
  final List<String> expansionWarnings;
  final String? note;

  const SkillSimulationSnapshot({
    required this.skill,
    required this.matched,
    required this.confidence,
    required this.matchSource,
    required this.extractedParameters,
    required this.expandedSteps,
    this.expansionWarnings = const [],
    this.note,
  });
}

class SkillDryRunComparison {
  final String testPrompt;
  final SkillSimulationSnapshot? original;
  final SkillSimulationSnapshot candidate;

  const SkillDryRunComparison({
    required this.testPrompt,
    this.original,
    required this.candidate,
  });
}

class PersonaSimulationSnapshot {
  final AgentPersona persona;
  final SkillMatchResult? routedSkill;
  final String? responsePreview;
  final String? note;

  const PersonaSimulationSnapshot({
    required this.persona,
    this.routedSkill,
    this.responsePreview,
    this.note,
  });
}

class PersonaDryRunComparison {
  final String testPrompt;
  final PersonaSimulationSnapshot? original;
  final PersonaSimulationSnapshot candidate;

  const PersonaDryRunComparison({
    required this.testPrompt,
    this.original,
    required this.candidate,
  });
}

class EvaluationService {
  final AiService _aiService;
  final CustomSkillService _skillService;
  final PersonaMemoryService _memoryService;

  EvaluationService(
    this._aiService, {
    CustomSkillService? skillService,
    PersonaMemoryService? memoryService,
  })  : _skillService = skillService ?? CustomSkillService(),
        _memoryService = memoryService ?? PersonaMemoryService();

  /// Computes a structured comparison between [original] (nullable for new skills)
  /// and [candidate].
  EvaluationDiffResult computeSkillDiff(
    CustomSkill? original,
    CustomSkill candidate,
  ) {
    final fields = <DiffFieldItem>[
      _fieldDiff('Name', original?.name ?? '(New)', candidate.name),
      _fieldDiff('Category', original?.category ?? '—', candidate.category),
      _fieldDiff(
          'Description', original?.description ?? '—', candidate.description),
      _fieldDiff(
        'Trigger Keywords',
        original?.triggerKeywords.join(', ') ?? '—',
        candidate.triggerKeywords.join(', '),
      ),
    ];

    final paramItems = _diffParameters(
      original?.parameters ?? const [],
      candidate.parameters,
    );
    final stepItems = _diffSteps(
      original?.steps ?? const [],
      candidate.steps,
    );

    final highlights = <String>[];
    if (original == null) {
      highlights.add(
        'New skill: ${candidate.parameters.length} parameters, ${candidate.steps.length} steps',
      );
    } else {
      final origConfirmCount =
          original.steps.where((s) => s.requiresConfirmation).length;
      final candConfirmCount =
          candidate.steps.where((s) => s.requiresConfirmation).length;
      if (candConfirmCount > origConfirmCount) {
        highlights.add(
            '+${candConfirmCount - origConfirmCount} safety confirmation gate(s)');
      }
      final addedParams =
          paramItems.where((p) => p.status == 'added').length;
      if (addedParams > 0) {
        highlights.add('+$addedParams new parameter(s)');
      }
      final stepDiffCount =
          stepItems.where((s) => s.status != 'unchanged').length;
      if (stepDiffCount > 0) {
        highlights.add('$stepDiffCount step change(s)');
      }
      final subSkillCount =
          candidate.steps.where((s) => s.isComposableReference).length;
      if (subSkillCount > 0) {
        highlights.add('Reuses $subSkillCount sub-skill step(s)');
      }
    }

    return EvaluationDiffResult(
      fields: fields,
      secondaryItems: paramItems,
      steps: stepItems,
      highlights: highlights,
    );
  }

  EvaluationDiffResult computePersonaDiff(
    AgentPersona? original,
    AgentPersona candidate, {
    List<CustomSkill>? availableSkills,
  }) {
    final skills = availableSkills ??
        _skillService.getAllSkills(includeDisabled: true, includeDrafts: true);
    final skillNameById = {for (final s in skills) s.id: s.name};

    final fields = <DiffFieldItem>[
      _fieldDiff('Name', original?.name ?? '(New)', candidate.name),
      _fieldDiff(
          'Description', original?.description ?? '—', candidate.description),
      _fieldDiff(
        'System Prompt',
        original?.systemPromptModifier ?? '—',
        candidate.systemPromptModifier,
      ),
      _fieldDiff(
        'Temperature',
        original?.temperatureOverride?.toStringAsFixed(1) ?? 'Default',
        candidate.temperatureOverride?.toStringAsFixed(1) ?? 'Default',
      ),
      _fieldDiff(
        'Memory',
        original == null
            ? '—'
            : (original.memoryConfig.enabled
                ? 'On (${original.memoryConfig.maxPromptChars} chars)'
                : 'Off'),
        candidate.memoryConfig.enabled
            ? 'On (${candidate.memoryConfig.maxPromptChars} chars)'
            : 'Off',
      ),
    ];

    final origSet = original?.assignedSkillIds.toSet() ?? <String>{};
    final candSet = candidate.assignedSkillIds.toSet();
    final allIds = {...origSet, ...candSet}.toList();

    final skillItems = <DiffEntryItem>[];
    for (final id in allIds) {
      final inOrig = origSet.contains(id);
      final inCand = candSet.contains(id);
      final label = skillNameById[id] ?? id;
      if (inCand && !inOrig) {
        skillItems.add(DiffEntryItem(
          title: label,
          status: 'added',
          afterText: id,
          badge: 'ADDED',
        ));
      } else if (!inCand && inOrig) {
        skillItems.add(DiffEntryItem(
          title: label,
          status: 'removed',
          beforeText: id,
          badge: 'REMOVED',
        ));
      } else {
        skillItems.add(DiffEntryItem(
          title: label,
          status: 'unchanged',
          afterText: id,
          badge: 'KEPT',
        ));
      }
    }

    final highlights = <String>[];
    if (original == null) {
      highlights.add('${candidate.assignedSkillIds.length} scoped skill(s)');
    } else {
      final added = skillItems.where((i) => i.status == 'added').length;
      final removed = skillItems.where((i) => i.status == 'removed').length;
      if (added > 0) highlights.add('+$added skill(s) scoped');
      if (removed > 0) highlights.add('-$removed skill(s) removed');
      if (original.systemPromptModifier != candidate.systemPromptModifier) {
        highlights.add('System prompt updated');
      }
      if (original.temperatureOverride != candidate.temperatureOverride) {
        highlights.add(
          'Temperature ${original.temperatureOverride?.toStringAsFixed(1) ?? "Default"} → ${candidate.temperatureOverride?.toStringAsFixed(1) ?? "Default"}',
        );
      }
      if (original.memoryConfig != candidate.memoryConfig) {
        highlights.add('Memory guardrails updated');
      }
    }

    return EvaluationDiffResult(
      fields: fields,
      secondaryItems: skillItems,
      highlights: highlights,
    );
  }

  /// Dry-runs a sample prompt against [original] (if present) and [candidate]
  /// without executing any device UI actions.
  Future<SkillDryRunComparison> simulateSkillDryRun({
    required String testPrompt,
    required CustomSkill candidate,
    CustomSkill? original,
    Map<String, String>? manualFallbackParams,
  }) async {
    final candidateSnapshot = await _simulateSingleSkill(
      testPrompt: testPrompt,
      skill: candidate,
      manualFallbackParams: manualFallbackParams,
    );
    final originalSnapshot = original != null
        ? await _simulateSingleSkill(
            testPrompt: testPrompt,
            skill: original,
            manualFallbackParams: manualFallbackParams,
          )
        : null;

    return SkillDryRunComparison(
      testPrompt: testPrompt,
      original: originalSnapshot,
      candidate: candidateSnapshot,
    );
  }

  Future<SkillSimulationSnapshot> _simulateSingleSkill({
    required String testPrompt,
    required CustomSkill skill,
    Map<String, String>? manualFallbackParams,
  }) async {
    SkillMatchResult? match;
    String? note;

    if (_aiService.isConfigured) {
      try {
        final router = SkillRouterService(_aiService);
        match = await router.routeTaskWithSkills(testPrompt, [skill]);
      } catch (e) {
        note = 'Router error: $e';
      }
    } else {
      note =
          'API key not configured — showing expanded steps using default/preview parameters.';
    }

    final extracted = <String, String>{
      if (manualFallbackParams != null) ...manualFallbackParams,
      ...?match?.extractedParameters,
    };
    for (final param in skill.parameters) {
      if (!extracted.containsKey(param.name)) {
        extracted[param.name] =
            param.defaultValue ?? '{${param.name}}';
      }
    }

    final expansion = _skillService.resolveExpandedSteps(
      skill,
      parameters: extracted,
    );

    return SkillSimulationSnapshot(
      skill: skill,
      matched: match != null,
      confidence: match?.confidence ?? 0.0,
      matchSource: match?.matchSource ?? 'direct_preview',
      extractedParameters: extracted,
      expandedSteps: expansion.steps,
      expansionWarnings: expansion.warnings,
      note: note,
    );
  }

  /// Dry-runs a sample prompt against [original] and [candidate] Personas,
  /// evaluating both skill scoping and simulated LLM persona response.
  Future<PersonaDryRunComparison> simulatePersonaDryRun({
    required String testPrompt,
    required AgentPersona candidate,
    AgentPersona? original,
    List<CustomSkill>? extraSkills,
  }) async {
    final candSnap = await _simulateSinglePersona(
      testPrompt: testPrompt,
      persona: candidate,
      extraSkills: extraSkills,
    );
    final origSnap = original != null
        ? await _simulateSinglePersona(
            testPrompt: testPrompt,
            persona: original,
            extraSkills: extraSkills,
          )
        : null;

    return PersonaDryRunComparison(
      testPrompt: testPrompt,
      original: origSnap,
      candidate: candSnap,
    );
  }

  Future<PersonaSimulationSnapshot> _simulateSinglePersona({
    required String testPrompt,
    required AgentPersona persona,
    List<CustomSkill>? extraSkills,
  }) async {
    final pool = <CustomSkill>[
      ..._skillService.getSkillsByIds(
        persona.assignedSkillIds,
        includeDisabled: false,
        includeDrafts: false,
      ),
      if (extraSkills != null)
        ...extraSkills.where((s) => persona.assignedSkillIds.contains(s.id)),
    ];

    // Deduplicate by ID
    final uniqueById = <String, CustomSkill>{};
    for (final s in pool) {
      uniqueById[s.id] = s;
    }

    SkillMatchResult? routed;
    String? preview;
    String? note;

    if (!_aiService.isConfigured) {
      note = 'API key not configured — configure API key in Settings to run live LLM simulation.';
      return PersonaSimulationSnapshot(
        persona: persona,
        routedSkill: null,
        responsePreview: null,
        note: note,
      );
    }

    try {
      final router = SkillRouterService(_aiService);
      routed = await router.routeTaskWithSkills(
        testPrompt,
        uniqueById.values.toList(),
        temperatureOverride: persona.temperatureOverride,
      );
    } catch (e) {
      note = 'Routing failed: $e';
    }

    try {
      final memoryLookupPersona = persona.isDraft &&
              persona.draftOfPersonaId != null
          ? persona.copyWith(id: persona.draftOfPersonaId)
          : persona;
      final memoryBlock = await _memoryService.buildPromptContext(
        memoryLookupPersona,
        queryText: testPrompt,
      );
      final sysPrompt = '''
You are acting as the "${persona.name}" Android assistant persona.
${persona.description}
${persona.systemPromptModifier.isNotEmpty ? 'PERSONA INSTRUCTIONS:\n${persona.systemPromptModifier}' : ''}
${memoryBlock.isNotEmpty ? memoryBlock : ''}
Briefly describe (in 2-4 sentences) how you would handle or respond to the user request below, respecting your persona constraints and safety rules.
''';
      final aiResp = await _aiService.sendTaskMessage(
        sysPrompt,
        'USER REQUEST: "$testPrompt"\nMATCHED SKILL: ${routed?.skill.name ?? "None (general reasoning)"}',
        temperatureOverride: persona.temperatureOverride,
        minMaxTokens: 1024,
      );
      preview = aiResp.content;
    } catch (e) {
      note = note ?? 'Preview failed: $e';
    }

    return PersonaSimulationSnapshot(
      persona: persona,
      routedSkill: routed,
      responsePreview: preview,
      note: note,
    );
  }

  DiffFieldItem _fieldDiff(String label, String before, String after) {
    return DiffFieldItem(
      label: label,
      before: before,
      after: after,
      isChanged: before.trim() != after.trim(),
    );
  }

  List<DiffEntryItem> _diffParameters(
    List<SkillParameter> before,
    List<SkillParameter> after,
  ) {
    final beforeByName = {for (final p in before) p.name: p};
    final afterByName = {for (final p in after) p.name: p};
    final allNames = {...beforeByName.keys, ...afterByName.keys};

    String summarize(SkillParameter p) =>
        '${p.type} • ${p.isRequired ? "Required" : "Optional"}${p.defaultValue != null ? " (default: ${p.defaultValue})" : ""} — ${p.description}';

    final result = <DiffEntryItem>[];
    for (final name in allNames) {
      final b = beforeByName[name];
      final a = afterByName[name];
      if (b == null && a != null) {
        result.add(DiffEntryItem(
          title: '{$name}',
          status: 'added',
          afterText: summarize(a),
          badge: 'ADDED',
        ));
      } else if (b != null && a == null) {
        result.add(DiffEntryItem(
          title: '{$name}',
          status: 'removed',
          beforeText: summarize(b),
          badge: 'REMOVED',
        ));
      } else if (b != null && a != null) {
        final bSum = summarize(b);
        final aSum = summarize(a);
        result.add(DiffEntryItem(
          title: '{$name}',
          status: bSum == aSum ? 'unchanged' : 'modified',
          beforeText: bSum,
          afterText: aSum,
          badge: bSum == aSum ? 'KEPT' : 'UPDATED',
        ));
      }
    }
    return result;
  }

  List<DiffEntryItem> _diffSteps(
    List<RecipeStep> before,
    List<RecipeStep> after,
  ) {
    final maxLen = before.length > after.length ? before.length : after.length;
    final result = <DiffEntryItem>[];

    String formatStep(RecipeStep s) {
      final extras = <String>[];
      if (s.actionTypeHint != null) extras.add(s.actionTypeHint!);
      if (s.isComposableReference) extras.add('ref:${s.referencedSkillId}');
      if (s.requiresConfirmation) extras.add('confirm');
      return '${s.instruction}${extras.isNotEmpty ? " [${extras.join(', ')}]" : ""}';
    }

    for (int i = 0; i < maxLen; i++) {
      final b = i < before.length ? before[i] : null;
      final a = i < after.length ? after[i] : null;

      if (b == null && a != null) {
        result.add(DiffEntryItem(
          title: 'Step ${i + 1}',
          status: 'added',
          afterText: formatStep(a),
          badge: a.requiresConfirmation ? 'ADDED • CONFIRM' : 'ADDED',
        ));
      } else if (b != null && a == null) {
        result.add(DiffEntryItem(
          title: 'Step ${i + 1}',
          status: 'removed',
          beforeText: formatStep(b),
          badge: 'REMOVED',
        ));
      } else if (b != null && a != null) {
        final bText = formatStep(b);
        final aText = formatStep(a);
        result.add(DiffEntryItem(
          title: 'Step ${i + 1}',
          status: bText == aText ? 'unchanged' : 'modified',
          beforeText: bText,
          afterText: aText,
          badge: bText == aText ? 'UNCHANGED' : 'MODIFIED',
        ));
      }
    }
    return result;
  }
}
