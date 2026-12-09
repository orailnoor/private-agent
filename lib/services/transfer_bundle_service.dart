import 'dart:convert';
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/custom_skill.dart';
import '../models/persona_memory.dart';
import '../models/transfer_bundle.dart';
import 'custom_skill_service.dart';
import 'persona_memory_service.dart';
import 'persona_service.dart';
import 'routine_scheduler_service.dart';
import 'routine_service.dart';
import 'trigger_registry.dart';

class TransferBundleService {
  final CustomSkillService _skillService;
  final PersonaService _personaService;
  final RoutineService _routineService;
  final RoutineSchedulerService? _schedulerService;
  final PersonaMemoryService _memoryService;

  TransferBundleService({
    CustomSkillService? skillService,
    PersonaService? personaService,
    RoutineService? routineService,
    RoutineSchedulerService? schedulerService,
    PersonaMemoryService? memoryService,
  })  : _skillService = skillService ?? CustomSkillService(),
        _personaService = personaService ?? PersonaService(),
        _routineService = routineService ?? RoutineService(),
        _schedulerService = schedulerService,
        _memoryService = memoryService ?? PersonaMemoryService();

  /// Computes full export selection including linked Persona, Unlock Skill,
  /// Assigned Skills, and recursive composable Sub-Skills when
  /// [includeDependencies] is true.
  DependencyResolutionResult resolveExportDependencies({
    required Set<String> directSkillIds,
    required Set<String> directPersonaIds,
    required Set<String> directRoutineIds,
    bool includeDependencies = true,
  }) {
    final allSkills = {
      for (final s in _skillService.getAllSkills(includeDisabled: true))
        s.id: s,
    };
    final allPersonas = {
      for (final p in _personaService.getAllPersonas()) p.id: p,
    };
    final allRoutines = {
      for (final r in _routineService.getAllRoutines()) r.id: r,
    };

    final finalSkills =
        directSkillIds.where(allSkills.containsKey).toSet();
    final finalPersonas =
        directPersonaIds.where(allPersonas.containsKey).toSet();
    final finalRoutines =
        directRoutineIds.where(allRoutines.containsKey).toSet();

    final skillRequiredBy = <String, Set<String>>{};
    final personaRequiredBy = <String, Set<String>>{};

    if (!includeDependencies) {
      return DependencyResolutionResult(
        directSkillIds: directSkillIds,
        directPersonaIds: directPersonaIds,
        directRoutineIds: directRoutineIds,
        finalSkillIds: finalSkills,
        finalPersonaIds: finalPersonas,
        finalRoutineIds: finalRoutines,
      );
    }

    // 1. Routines -> Personas & Unlock Skills
    for (final routineId in finalRoutines) {
      final routine = allRoutines[routineId]!;
      if (allPersonas.containsKey(routine.personaId)) {
        finalPersonas.add(routine.personaId);
        if (!directPersonaIds.contains(routine.personaId)) {
          personaRequiredBy
              .putIfAbsent(routine.personaId, () => {})
              .add(routine.name);
        }
      }
      final unlockId = routine.unlockSkillId;
      if (unlockId != null && allSkills.containsKey(unlockId)) {
        finalSkills.add(unlockId);
        if (!directSkillIds.contains(unlockId)) {
          skillRequiredBy.putIfAbsent(unlockId, () => {}).add(routine.name);
        }
      }
    }

    // 2. Personas -> Assigned Skills
    for (final personaId in finalPersonas) {
      final persona = allPersonas[personaId]!;
      for (final skillId in persona.assignedSkillIds) {
        if (allSkills.containsKey(skillId)) {
          finalSkills.add(skillId);
          if (!directSkillIds.contains(skillId)) {
            skillRequiredBy.putIfAbsent(skillId, () => {}).add(persona.name);
          }
        }
      }
    }

    // 3. Composable Skills -> Referenced Sub-Skills (BFS with cycle guard)
    final queue = finalSkills.toList();
    final visited = <String>{...finalSkills};
    while (queue.isNotEmpty) {
      final currentId = queue.removeAt(0);
      final skill = allSkills[currentId];
      if (skill == null) continue;
      for (final refId in skill.referencedSkillIds) {
        if (!allSkills.containsKey(refId)) continue;
        if (!directSkillIds.contains(refId)) {
          skillRequiredBy.putIfAbsent(refId, () => {}).add(skill.name);
        }
        if (visited.add(refId)) {
          finalSkills.add(refId);
          queue.add(refId);
        }
      }
    }

    return DependencyResolutionResult(
      directSkillIds: directSkillIds,
      directPersonaIds: directPersonaIds,
      directRoutineIds: directRoutineIds,
      finalSkillIds: finalSkills,
      finalPersonaIds: finalPersonas,
      finalRoutineIds: finalRoutines,
      skillRequiredBy: skillRequiredBy,
      personaRequiredBy: personaRequiredBy,
    );
  }

  /// Builds a clean portable [TransferBundle] for the selected IDs.
  TransferBundle buildBundle(
    DependencyResolutionResult selection, {
    Map<String, PersonaMemoryState> personaMemories = const {},
  }) {
    final allSkills = _skillService.getAllSkills(includeDisabled: true);
    final allPersonas = _personaService.getAllPersonas();
    final allRoutines = _routineService.getAllRoutines();

    final filteredMemories = <String, PersonaMemoryState>{};
    for (final personaId in selection.finalPersonaIds) {
      final mem = personaMemories[personaId];
      if (mem != null && !mem.isEmpty) {
        filteredMemories[personaId] = mem.copyWith(personaId: personaId);
      }
    }

    return TransferBundle(
      skills: allSkills
          .where((s) => selection.finalSkillIds.contains(s.id))
          .map((s) => s.copyWith(
                clearDraftOfSkillId: true,
                clearPreviousVersionSnapshot: true,
              ))
          .toList(),
      personas: allPersonas
          .where((p) => selection.finalPersonaIds.contains(p.id))
          .map((p) => p.copyWith(
                clearDraftOfPersonaId: true,
                clearPreviousVersionSnapshot: true,
              ))
          .toList(),
      routines: allRoutines
          .where((r) => selection.finalRoutineIds.contains(r.id))
          .toList(),
      personaMemories: filteredMemories,
    );
  }

  /// Async bundle builder that loads fresh persisted memory states from disk.
  Future<TransferBundle> buildBundleAsync(
    DependencyResolutionResult selection, {
    bool includePersonaMemories = true,
  }) async {
    final memories = <String, PersonaMemoryState>{};
    if (includePersonaMemories) {
      for (final personaId in selection.finalPersonaIds) {
        final mem = await _memoryService.loadMemory(personaId);
        if (!mem.isEmpty) {
          memories[personaId] = mem;
        }
      }
    }
    return buildBundle(selection, personaMemories: memories);
  }

  /// Strictly parses a `privateagent_bundle_v1` JSON string and builds an
  /// interactive [ImportReviewPlan] with conflict detection and local diffs.
  ImportReviewPlan analyzeBundleJson(String rawJson) {
    final trimmed = rawJson.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Bundle JSON is empty.');
    }

    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected a JSON object for TransferBundle.');
    }

    final bundle = TransferBundle.fromJson(decoded);
    if (bundle.totalItems == 0) {
      throw const FormatException(
        'Bundle contains no skills, personas, or routines.',
      );
    }

    final localSkills = _skillService.getAllSkills(includeDisabled: true);
    final localPersonas = _personaService.getAllPersonas();
    final localRoutines = _routineService.getAllRoutines();
    final activePersonaId = _personaService.getActivePersona().id;

    final skillReviews = bundle.skills.map((incoming) {
      final match = _findSkillConflict(incoming, localSkills);
      final local = match?.item;
      return ImportItemReview<CustomSkill>(
        item: incoming,
        id: incoming.id,
        title: incoming.name,
        subtitle:
            '${incoming.category} • ${incoming.steps.length} steps • ${incoming.parameters.length} vars',
        hasConflict: local != null,
        conflictReason: match?.reason,
        existingLocalItem: local,
        diffLines: local != null ? _buildSkillDiffLines(local, incoming) : const [],
        conflictAction:
            local != null ? ImportConflictAction.clone : ImportConflictAction.overwrite,
      );
    }).toList();

    final personaReviews = bundle.personas.map((incoming) {
      final match = _findPersonaConflict(incoming, localPersonas);
      final local = match?.item;
      final incomingMem = bundle.personaMemories[incoming.id];
      final memSubtitle = incomingMem != null && !incomingMem.isEmpty
          ? ' • Mem: ${incomingMem.coreFacts.length}F/${incomingMem.entityProfiles.length}C/${incomingMem.episodes.length}E'
          : '';
      return ImportItemReview<AgentPersona>(
        item: incoming,
        id: incoming.id,
        title: incoming.name,
        subtitle: '${incoming.assignedSkillIds.length} scoped skills$memSubtitle',
        hasConflict: local != null,
        conflictReason: match?.reason,
        existingLocalItem: local,
        diffLines: local != null
            ? _buildPersonaDiffLines(local, incoming,
                incomingMemory: incomingMem)
            : (incomingMem != null && !incomingMem.isEmpty
                ? ['Includes Persona Memory (${incomingMem.summaryCountsLabel})']
                : const []),
        isActiveOrCritical: local != null && local.id == activePersonaId,
        conflictAction:
            local != null ? ImportConflictAction.clone : ImportConflictAction.overwrite,
      );
    }).toList();

    final routineReviews = bundle.routines.map((incoming) {
      final match = _findRoutineConflict(incoming, localRoutines);
      final local = match?.item;
      final triggerSummary =
          TriggerRegistry().summarizeRoutineTriggers(incoming);
      final reqPerms =
          TriggerRegistry().requiredPermissionsForRoutine(incoming);
      final newRoutineHints = local == null && reqPerms.isNotEmpty
          ? [
              'Requires: ${reqPerms.map((p) => p.displayName).join(', ')}',
            ]
          : const <String>[];
      return ImportItemReview<AutonomousRoutine>(
        item: incoming,
        id: incoming.id,
        title: incoming.name,
        subtitle:
            'Persona: ${incoming.personaId} • ${incoming.executionMode.name} • $triggerSummary',
        hasConflict: local != null,
        conflictReason: match?.reason,
        existingLocalItem: local,
        diffLines: local != null
            ? _buildRoutineDiffLines(local, incoming)
            : newRoutineHints,
        isActiveOrCritical: local != null && local.isEnabled,
        conflictAction:
            local != null ? ImportConflictAction.clone : ImportConflictAction.overwrite,
      );
    }).toList();

    return ImportReviewPlan(
      bundle: bundle,
      skillReviews: skillReviews,
      personaReviews: personaReviews,
      routineReviews: routineReviews,
    );
  }

  /// Checks whether any items currently marked for import depend on Skills or
  /// Personas that are neither locally present nor queued for import.
  List<ImportMissingDependency> findMissingDependencies(ImportReviewPlan plan) {
    final localSkillIds = _skillService
        .getAllSkills(includeDisabled: true)
        .map((s) => s.id)
        .toSet();
    final localPersonaIds =
        _personaService.getAllPersonas().map((p) => p.id).toSet();

    final bundleSkillIds = plan.skillReviews.map((r) => r.id).toSet();
    final bundlePersonaIds = plan.personaReviews.map((r) => r.id).toSet();

    final importingSkillIds = plan.skillReviews
        .where((r) => r.willBeApplied)
        .map((r) => r.id)
        .toSet();
    final importingPersonaIds = plan.personaReviews
        .where((r) => r.willBeApplied)
        .map((r) => r.id)
        .toSet();

    bool skillAvailable(String id) =>
        localSkillIds.contains(id) || importingSkillIds.contains(id);
    bool personaAvailable(String id) =>
        localPersonaIds.contains(id) || importingPersonaIds.contains(id);

    final missing = <ImportMissingDependency>[];

    for (final review in plan.skillReviews) {
      if (!review.willBeApplied) continue;
      for (final refId in review.item.referencedSkillIds) {
        if (!skillAvailable(refId)) {
          missing.add(ImportMissingDependency(
            consumerType: 'skill',
            consumerId: review.id,
            consumerName: review.title,
            missingType: 'skill',
            missingId: refId,
            availableInBundle: bundleSkillIds.contains(refId),
          ));
        }
      }
    }

    for (final review in plan.personaReviews) {
      if (!review.willBeApplied) continue;
      for (final skillId in review.item.assignedSkillIds) {
        if (!skillAvailable(skillId)) {
          missing.add(ImportMissingDependency(
            consumerType: 'persona',
            consumerId: review.id,
            consumerName: review.title,
            missingType: 'skill',
            missingId: skillId,
            availableInBundle: bundleSkillIds.contains(skillId),
          ));
        }
      }
    }

    for (final review in plan.routineReviews) {
      if (!review.willBeApplied) continue;
      final r = review.item;
      if (!personaAvailable(r.personaId)) {
        missing.add(ImportMissingDependency(
          consumerType: 'routine',
          consumerId: review.id,
          consumerName: review.title,
          missingType: 'persona',
          missingId: r.personaId,
          availableInBundle: bundlePersonaIds.contains(r.personaId),
        ));
      }
      if (r.unlockSkillId != null &&
          r.unlockSkillId!.isNotEmpty &&
          !skillAvailable(r.unlockSkillId!)) {
        missing.add(ImportMissingDependency(
          consumerType: 'routine',
          consumerId: review.id,
          consumerName: review.title,
          missingType: 'skill',
          missingId: r.unlockSkillId!,
          availableInBundle: bundleSkillIds.contains(r.unlockSkillId!),
        ));
      }
    }

    return missing;
  }

  /// Applies [plan] selectively in dependency order (`Skills -> Personas -> Routines`),
  /// remapping intra-bundle references whenever items are cloned or name-overwritten.
  Future<ImportApplyResult> applyImportPlan(
    ImportReviewPlan plan, {
    bool syncRoutineSchedules = true,
  }) async {
    int added = 0;
    int overwritten = 0;
    int cloned = 0;
    int skipped = 0;

    final stamp = DateTime.now().millisecondsSinceEpoch;
    final skillIdRemap = <String, String>{};
    final personaIdRemap = <String, String>{};

    // 1. Pre-compute final IDs for Skills & Personas so references remap cleanly
    int cloneSeq = 1;
    final skillsToSave = <CustomSkill>[];
    for (final review in plan.skillReviews) {
      if (!review.willBeApplied) {
        skipped++;
        continue;
      }

      final incoming = review.item;
      if (!review.hasConflict) {
        skillIdRemap[incoming.id] = incoming.id;
        added++;
      } else if (review.conflictAction == ImportConflictAction.overwrite) {
        final targetId = review.existingLocalItem!.id;
        skillIdRemap[incoming.id] = targetId;
        overwritten++;
      } else {
        final clonedId = '${incoming.id}_imp_${stamp}_${cloneSeq++}';
        skillIdRemap[incoming.id] = clonedId;
        cloned++;
      }
    }

    for (final review in plan.skillReviews) {
      if (!review.willBeApplied) continue;
      final incoming = review.item;
      final targetId = skillIdRemap[incoming.id]!;
      final isClone =
          review.hasConflict && review.conflictAction == ImportConflictAction.clone;
      final isOverwrite =
          review.hasConflict && review.conflictAction == ImportConflictAction.overwrite;

      final remappedSteps = incoming.steps.map((step) {
        if (step.isComposableReference &&
            skillIdRemap.containsKey(step.referencedSkillId)) {
          return step.copyWith(
            referencedSkillId: skillIdRemap[step.referencedSkillId],
          );
        }
        return step;
      }).toList();

      skillsToSave.add(incoming.copyWith(
        id: targetId,
        name: isClone ? '${incoming.name} (Imported)' : incoming.name,
        isSystemTemplate: isOverwrite
            ? review.existingLocalItem!.isSystemTemplate
            : false,
        steps: remappedSteps,
        clearDraftOfSkillId: true,
        clearPreviousVersionSnapshot: true,
      ));
    }

    // 2. Personas
    final personasToSave = <AgentPersona>[];
    for (final review in plan.personaReviews) {
      if (!review.willBeApplied) {
        skipped++;
        continue;
      }

      final incoming = review.item;
      if (!review.hasConflict) {
        personaIdRemap[incoming.id] = incoming.id;
        added++;
      } else if (review.conflictAction == ImportConflictAction.overwrite) {
        final targetId = review.existingLocalItem!.id;
        personaIdRemap[incoming.id] = targetId;
        overwritten++;
      } else {
        final clonedId = '${incoming.id}_imp_${stamp}_${cloneSeq++}';
        personaIdRemap[incoming.id] = clonedId;
        cloned++;
      }
    }

    final pendingMemoryOps = <Future<void> Function()>[];
    for (final review in plan.personaReviews) {
      if (!review.willBeApplied) continue;
      final incoming = review.item;
      final targetId = personaIdRemap[incoming.id]!;
      final isClone =
          review.hasConflict && review.conflictAction == ImportConflictAction.clone;
      final isOverwrite =
          review.hasConflict && review.conflictAction == ImportConflictAction.overwrite;

      final remappedSkillIds = incoming.assignedSkillIds
          .map((sid) => skillIdRemap[sid] ?? sid)
          .toList();

      final savedPersona = incoming.copyWith(
        id: targetId,
        name: isClone ? '${incoming.name} (Imported)' : incoming.name,
        isDefault: isOverwrite ? review.existingLocalItem!.isDefault : false,
        assignedSkillIds: remappedSkillIds,
        clearDraftOfPersonaId: true,
        clearPreviousVersionSnapshot: true,
      );
      personasToSave.add(savedPersona);

      final incomingMem = plan.bundle.personaMemories[incoming.id];
      if (incomingMem != null && !incomingMem.isEmpty) {
        pendingMemoryOps.add(() async {
          if (isOverwrite && !plan.overwriteReplacesMemory) {
            await _memoryService.mergeMemory(
              targetId,
              incomingMem,
              savedPersona.memoryConfig,
            );
          } else {
            await _memoryService.replaceMemory(
              incomingMem.copyWith(personaId: targetId),
            );
          }
        });
      }
    }

    // 3. Routines
    final routinesToSave = <AutonomousRoutine>[];
    for (final review in plan.routineReviews) {
      if (!review.willBeApplied) {
        skipped++;
        continue;
      }

      final incoming = review.item;
      late final String targetId;
      final isClone =
          review.hasConflict && review.conflictAction == ImportConflictAction.clone;

      if (!review.hasConflict) {
        targetId = incoming.id;
        added++;
      } else if (review.conflictAction == ImportConflictAction.overwrite) {
        targetId = review.existingLocalItem!.id;
        overwritten++;
      } else {
        targetId = '${incoming.id}_imp_${stamp}_${cloneSeq++}';
        cloned++;
      }

      final remappedPersonaId =
          personaIdRemap[incoming.personaId] ?? incoming.personaId;
      final remappedUnlockId = incoming.unlockSkillId != null
          ? (skillIdRemap[incoming.unlockSkillId!] ?? incoming.unlockSkillId)
          : null;

      routinesToSave.add(incoming.copyWith(
        id: targetId,
        name: isClone ? '${incoming.name} (Imported)' : incoming.name,
        personaId: remappedPersonaId,
        unlockSkillId: remappedUnlockId,
      ));
    }

    // 4. Persist in dependency order
    if (skillsToSave.isNotEmpty) {
      await _skillService.applyImportedSkills(skillsToSave);
    }
    if (personasToSave.isNotEmpty) {
      await _personaService.applyImportedPersonas(personasToSave);
      for (final op in pendingMemoryOps) {
        await op();
      }
    }
    if (routinesToSave.isNotEmpty) {
      await _routineService.applyImportedRoutines(routinesToSave);
      if (syncRoutineSchedules) {
        await (_schedulerService ?? RoutineSchedulerService())
            .syncAllSchedules();
      }
    }

    return ImportApplyResult(
      addedCount: added,
      overwrittenCount: overwritten,
      clonedCount: cloned,
      skippedCount: skipped,
      routinesChanged: routinesToSave.isNotEmpty,
    );
  }

  _ConflictMatch<CustomSkill>? _findSkillConflict(
    CustomSkill incoming,
    List<CustomSkill> locals,
  ) {
    for (final local in locals) {
      if (local.id == incoming.id) {
        return _ConflictMatch(local, 'Matching ID');
      }
    }
    final incomingName = incoming.name.trim().toLowerCase();
    for (final local in locals) {
      if (local.name.trim().toLowerCase() == incomingName) {
        return _ConflictMatch(local, 'Matching Name');
      }
    }
    return null;
  }

  _ConflictMatch<AgentPersona>? _findPersonaConflict(
    AgentPersona incoming,
    List<AgentPersona> locals,
  ) {
    for (final local in locals) {
      if (local.id == incoming.id) {
        return _ConflictMatch(local, 'Matching ID');
      }
    }
    final incomingName = incoming.name.trim().toLowerCase();
    for (final local in locals) {
      if (local.name.trim().toLowerCase() == incomingName) {
        return _ConflictMatch(local, 'Matching Name');
      }
    }
    return null;
  }

  _ConflictMatch<AutonomousRoutine>? _findRoutineConflict(
    AutonomousRoutine incoming,
    List<AutonomousRoutine> locals,
  ) {
    for (final local in locals) {
      if (local.id == incoming.id) {
        return _ConflictMatch(local, 'Matching ID');
      }
    }
    final incomingName = incoming.name.trim().toLowerCase();
    for (final local in locals) {
      if (local.name.trim().toLowerCase() == incomingName) {
        return _ConflictMatch(local, 'Matching Name');
      }
    }
    return null;
  }

  List<String> _buildSkillDiffLines(CustomSkill local, CustomSkill incoming) {
    final diffs = <String>[];
    if (local.name != incoming.name) {
      diffs.add('Name: "${local.name}" → "${incoming.name}"');
    }
    if (local.description != incoming.description) {
      diffs.add('Description updated');
    }
    if (local.steps.length != incoming.steps.length) {
      diffs.add('Steps: ${local.steps.length} → ${incoming.steps.length}');
    } else if (jsonEncode(local.steps.map((s) => s.toJson()).toList()) !=
        jsonEncode(incoming.steps.map((s) => s.toJson()).toList())) {
      diffs.add('Step instructions/actions modified');
    }
    if (local.parameters.length != incoming.parameters.length) {
      diffs.add(
          'Parameters: ${local.parameters.length} → ${incoming.parameters.length}');
    }
    if (diffs.isEmpty) diffs.add('Identical configuration');
    return diffs;
  }

  List<String> _buildPersonaDiffLines(
    AgentPersona local,
    AgentPersona incoming, {
    PersonaMemoryState? incomingMemory,
  }) {
    final diffs = <String>[];
    if (local.name != incoming.name) {
      diffs.add('Name: "${local.name}" → "${incoming.name}"');
    }
    if (local.systemPromptModifier != incoming.systemPromptModifier) {
      diffs.add('System prompt instructions modified');
    }
    if (local.assignedSkillIds.length != incoming.assignedSkillIds.length ||
        !local.assignedSkillIds.toSet().containsAll(incoming.assignedSkillIds)) {
      diffs.add(
          'Scoped skills: ${local.assignedSkillIds.length} → ${incoming.assignedSkillIds.length}');
    }
    if (local.temperatureOverride != incoming.temperatureOverride) {
      diffs.add(
          'Temperature: ${local.temperatureOverride?.toStringAsFixed(1) ?? "Default"} → ${incoming.temperatureOverride?.toStringAsFixed(1) ?? "Default"}');
    }
    if (local.memoryConfig != incoming.memoryConfig) {
      diffs.add('Memory guardrails modified');
    }
    if (incomingMemory != null && !incomingMemory.isEmpty) {
      diffs.add('Includes Persona Memory (${incomingMemory.summaryCountsLabel})');
    }
    if (diffs.isEmpty) diffs.add('Identical configuration');
    return diffs;
  }

  List<String> _buildRoutineDiffLines(
      AutonomousRoutine local, AutonomousRoutine incoming) {
    final diffs = <String>[];
    if (local.name != incoming.name) {
      diffs.add('Name: "${local.name}" → "${incoming.name}"');
    }
    if (local.goalPrompt != incoming.goalPrompt) {
      diffs.add('Goal prompt modified');
    }
    if (local.personaId != incoming.personaId) {
      diffs.add('Persona: ${local.personaId} → ${incoming.personaId}');
    }
    if (local.executionMode != incoming.executionMode) {
      diffs.add(
          'Mode: ${local.executionMode.name} → ${incoming.executionMode.name}');
    }
    if (local.telegramNotifyLevel != incoming.telegramNotifyLevel) {
      diffs.add(
          'Telegram updates: ${local.telegramNotifyLevel.label} → ${incoming.telegramNotifyLevel.label}');
    }
    if (local.activeUserPolicy != incoming.activeUserPolicy) {
      diffs.add(
          'Active-user policy: ${local.activeUserPolicy.label} → ${incoming.activeUserPolicy.label}');
    }
    final localTriggersJson = jsonEncode(
      local.effectiveTriggers.map((t) => t.toJson()).toList(),
    );
    final incomingTriggersJson = jsonEncode(
      incoming.effectiveTriggers.map((t) => t.toJson()).toList(),
    );
    if (localTriggersJson != incomingTriggersJson) {
      final reg = TriggerRegistry();
      diffs.add(
          'Triggers: ${reg.summarizeRoutineTriggers(local)} → ${reg.summarizeRoutineTriggers(incoming)}');
    }
    final reqPerms = TriggerRegistry().requiredPermissionsForRoutine(incoming);
    if (reqPerms.isNotEmpty) {
      diffs.add('Requires: ${reqPerms.map((p) => p.displayName).join(', ')}');
    }
    if (diffs.isEmpty) diffs.add('Identical configuration');
    return diffs;
  }
}

class _ConflictMatch<T> {
  final T item;
  final String reason;
  const _ConflictMatch(this.item, this.reason);
}
