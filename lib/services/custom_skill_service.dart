import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/custom_skill.dart';

class ResolvedRecipeStep {
  final RecipeStep step;
  final String sourceSkillId;
  final String sourceSkillName;
  final Map<String, String> effectiveParameters;
  final bool isFromSubSkill;

  ResolvedRecipeStep({
    required this.step,
    required this.sourceSkillId,
    required this.sourceSkillName,
    required this.effectiveParameters,
    this.isFromSubSkill = false,
  });

  String applyParameters(String text) {
    var result = text;
    effectiveParameters.forEach((key, value) {
      result = result.replaceAll('{$key}', value);
    });
    return result;
  }
}

class SkillExpansionResult {
  final List<ResolvedRecipeStep> steps;
  final List<String> warnings;

  const SkillExpansionResult({
    required this.steps,
    this.warnings = const [],
  });

  bool get hasWarnings => warnings.isNotEmpty;
}

class SkillReferenceSummary {
  final List<CustomSkill> referencingSkills;
  final List<AgentPersona> referencingPersonas;
  final List<AutonomousRoutine> referencingRoutines;

  const SkillReferenceSummary({
    this.referencingSkills = const [],
    this.referencingPersonas = const [],
    this.referencingRoutines = const [],
  });

  bool get hasReferences =>
      referencingSkills.isNotEmpty ||
      referencingPersonas.isNotEmpty ||
      referencingRoutines.isNotEmpty;
}

class CustomSkillService {
  static final CustomSkillService _instance = CustomSkillService._internal();
  factory CustomSkillService() => _instance;
  CustomSkillService._internal();

  List<CustomSkill> _skills = [];
  bool _isLoaded = false;
  bool _skipDiskIoForTest = false;
  Future<Directory> Function()? _directoryProvider;

  final ValueNotifier<int> skillsChangedNotifier = ValueNotifier(0);

  @visibleForTesting
  void configureForTest({
    List<CustomSkill>? initialSkills,
    Future<Directory> Function()? directoryProvider,
    bool skipDiskIo = false,
  }) {
    _skills = initialSkills != null ? List.from(initialSkills) : [];
    _directoryProvider = directoryProvider;
    _skipDiskIoForTest = skipDiskIo;
    _isLoaded = true;
    skillsChangedNotifier.value++;
  }

  Future<File> get _localFile async {
    final directory = _directoryProvider != null
        ? await _directoryProvider!()
        : await getApplicationDocumentsDirectory();
    return File('${directory.path}/custom_skills.json');
  }

  Future<void> init() async {
    if (_isLoaded) return;
    try {
      final file = await _localFile;
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.trim().isNotEmpty) {
          final decoded = jsonDecode(content) as List;
          _skills = decoded
              .map((item) => CustomSkill.fromJson(item as Map<String, dynamic>))
              .toList();
          _isLoaded = true;
          skillsChangedNotifier.value++;
          return;
        }
      }
    } catch (_) {
      // Fall back to defaults on error
    }

    _skills = _getDefaultTemplates();
    await _saveAll();
    _isLoaded = true;
    skillsChangedNotifier.value++;
  }

  List<CustomSkill> getAllSkills({
    bool includeDisabled = false,
    bool includeDrafts = false,
  }) {
    return List.unmodifiable(_skills.where((s) {
      if (!includeDrafts && s.isDraft) return false;
      if (!includeDisabled && !s.isEnabled) return false;
      return true;
    }));
  }

  List<CustomSkill> getDraftSkills() {
    return List.unmodifiable(_skills.where((s) => s.isDraft));
  }

  CustomSkill? getDraftForSkill(String parentSkillId) {
    for (final skill in _skills) {
      if (skill.draftOfSkillId == parentSkillId) return skill;
    }
    return null;
  }

  List<CustomSkill> getSkillsByIds(
    List<String> ids, {
    bool includeDisabled = false,
    bool includeDrafts = false,
  }) {
    final set = ids.toSet();
    return _skills.where((s) {
      if (!set.contains(s.id)) return false;
      if (!includeDrafts && s.isDraft) return false;
      if (!includeDisabled && !s.isEnabled) return false;
      return true;
    }).toList();
  }

  CustomSkill? getSkillById(String id) {
    for (final s in _skills) {
      if (s.id == id) return s;
    }
    return null;
  }

  Future<void> saveSkill(CustomSkill skill) async {
    final index = _skills.indexWhere((s) => s.id == skill.id);
    if (index >= 0) {
      _skills[index] = skill.copyWith(updatedAt: DateTime.now());
    } else {
      _skills.add(skill);
    }
    await _saveAll();
    skillsChangedNotifier.value++;
  }

  /// Stores or updates an isolated candidate draft linked to [draft.draftOfSkillId].
  /// Keeps at most one active draft per parent skill so evaluations remain clear.
  Future<CustomSkill> saveDraft(CustomSkill draft) async {
    final parentId = draft.draftOfSkillId;
    if (parentId != null && parentId.isNotEmpty) {
      _skills.removeWhere(
        (s) => s.isDraft && s.draftOfSkillId == parentId && s.id != draft.id,
      );
    }
    final normalizedDraft = draft.copyWith(updatedAt: DateTime.now());
    final index = _skills.indexWhere((s) => s.id == normalizedDraft.id);
    if (index >= 0) {
      _skills[index] = normalizedDraft;
    } else {
      _skills.add(normalizedDraft);
    }
    await _saveAll();
    skillsChangedNotifier.value++;
    return normalizedDraft;
  }

  /// Promotes an isolated draft in-place onto its original skill ID while
  /// preserving persona/routine/sub-skill references and storing a one-step
  /// rollback snapshot.
  Future<CustomSkill?> promoteDraft(String draftId) async {
    final draft = getSkillById(draftId);
    if (draft == null) return null;

    final parentId = draft.draftOfSkillId;
    final parentIndex =
        parentId != null ? _skills.indexWhere((s) => s.id == parentId) : -1;

    if (parentIndex < 0) {
      // Parent no longer exists: promote standalone cleanly.
      final standalone = draft.copyWith(
        clearDraftOfSkillId: true,
        updatedAt: DateTime.now(),
      );
      await saveSkill(standalone);
      return standalone;
    }

    final original = _skills[parentIndex];
    final snapshot = original.toJson(includeSnapshot: false);

    final promoted = draft.copyWith(
      id: original.id,
      isSystemTemplate: original.isSystemTemplate,
      createdAt: original.createdAt,
      updatedAt: DateTime.now(),
      clearDraftOfSkillId: true,
      previousVersionSnapshot: snapshot,
    );

    _skills[parentIndex] = promoted;
    _skills.removeWhere((s) => s.id == draftId);
    await _saveAll();
    skillsChangedNotifier.value++;
    return promoted;
  }

  /// Promotes a draft as a brand-new independent skill without altering the original.
  Future<CustomSkill?> promoteDraftAsNew(
    String draftId, {
    String? customName,
  }) async {
    final draft = getSkillById(draftId);
    if (draft == null) return null;

    final newId = 'skill_${DateTime.now().microsecondsSinceEpoch}';
    final created = draft.copyWith(
      id: newId,
      name: customName ?? draft.name.replaceAll(RegExp(r'\s*\(AI Draft\)$'), ''),
      isSystemTemplate: false,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      clearDraftOfSkillId: true,
      clearPreviousVersionSnapshot: true,
    );

    _skills.removeWhere((s) => s.id == draftId);
    _skills.add(created);
    await _saveAll();
    skillsChangedNotifier.value++;
    return created;
  }

  /// Restores the prior version stored in [previousVersionSnapshot] in-place.
  Future<CustomSkill?> rollbackSkill(String skillId) async {
    final index = _skills.indexWhere((s) => s.id == skillId);
    if (index < 0) return null;

    final current = _skills[index];
    final snapshot = current.previousVersionSnapshot;
    if (snapshot == null) return null;

    final restored = CustomSkill.fromJson(snapshot).copyWith(
      id: current.id,
      isSystemTemplate: current.isSystemTemplate,
      clearDraftOfSkillId: true,
      clearPreviousVersionSnapshot: true,
      updatedAt: DateTime.now(),
    );

    _skills[index] = restored;
    await _saveAll();
    skillsChangedNotifier.value++;
    return restored;
  }

  Future<void> discardDraft(String draftId) async {
    _skills.removeWhere((s) => s.id == draftId && s.isDraft);
    await _saveAll();
    skillsChangedNotifier.value++;
  }

  Future<void> deleteSkill(String id) async {
    _skills.removeWhere((s) => s.id == id || s.draftOfSkillId == id);
    await _saveAll();
    skillsChangedNotifier.value++;
  }

  Future<void> toggleSkill(String id, bool isEnabled) async {
    final index = _skills.indexWhere((s) => s.id == id);
    if (index >= 0) {
      _skills[index] = _skills[index].copyWith(isEnabled: isEnabled);
      await _saveAll();
      skillsChangedNotifier.value++;
    }
  }

  Future<void> applyImportedSkills(List<CustomSkill> importedSkills) async {
    for (final skill in importedSkills) {
      final cleanSkill = skill.copyWith(
        clearDraftOfSkillId: true,
        clearPreviousVersionSnapshot: true,
      );
      final idx = _skills.indexWhere((s) => s.id == cleanSkill.id);
      if (idx >= 0) {
        _skills[idx] = cleanSkill;
      } else {
        _skills.add(cleanSkill);
      }
    }
    await _saveAll();
    skillsChangedNotifier.value++;
  }

  /// Finds all active skills, personas, and routines referencing [skillId].
  SkillReferenceSummary findReferences(
    String skillId, {
    required List<AgentPersona> personas,
    required List<AutonomousRoutine> routines,
  }) {
    final refSkills = _skills
        .where((s) =>
            !s.isDraft && s.id != skillId && s.referencedSkillIds.contains(skillId))
        .toList();
    final refPersonas = personas
        .where((p) => !p.isDraft && p.assignedSkillIds.contains(skillId))
        .toList();
    final refRoutines =
        routines.where((r) => r.unlockSkillId == skillId).toList();

    return SkillReferenceSummary(
      referencingSkills: refSkills,
      referencingPersonas: refPersonas,
      referencingRoutines: refRoutines,
    );
  }

  /// Expands any composable `referencedSkillId` steps recursively with cycle
  /// protection and parameter mapping resolution.
  SkillExpansionResult resolveExpandedSteps(
    CustomSkill skill, {
    Map<String, String> parameters = const {},
    int maxDepth = 5,
    CustomSkill? Function(String id)? skillLookup,
  }) {
    final resolved = <ResolvedRecipeStep>[];
    final warnings = <String>[];

    // Seed defaults for missing optional parameters on root skill
    final rootParams = _withDefaults(skill, parameters);

    void expand(
      CustomSkill current,
      Map<String, String> currentParams,
      Set<String> visited,
      int depth,
      bool isFromSubSkill,
      RecipeStep? parentCheckpointStep,
    ) {
      var appliedParentGate = false;

      for (final rawStep in current.steps) {
        if (rawStep.isComposableReference) {
          final targetId = rawStep.referencedSkillId!;
          if (visited.contains(targetId)) {
            warnings.add(
              'Cycle detected referencing skill "$targetId" from "${current.name}"; skipped.',
            );
            continue;
          }
          if (depth >= maxDepth) {
            warnings.add(
              'Max nesting depth ($maxDepth) reached when expanding "$targetId"; skipped.',
            );
            continue;
          }

          final targetSkill = skillLookup?.call(targetId) ?? getSkillById(targetId);
          if (targetSkill == null) {
            warnings.add(
              'Referenced skill "$targetId" was not found; falling back to step instruction.',
            );
            resolved.add(
              ResolvedRecipeStep(
                step: rawStep,
                sourceSkillId: current.id,
                sourceSkillName: current.name,
                effectiveParameters: currentParams,
                isFromSubSkill: isFromSubSkill,
              ),
            );
            continue;
          }

          final childParams = _resolveChildParameters(
            targetSkill: targetSkill,
            parentParams: currentParams,
            mappings: rawStep.parameterMappings,
          );

          expand(
            targetSkill,
            childParams,
            {...visited, targetId},
            depth + 1,
            true,
            rawStep.requiresConfirmation ? rawStep : null,
          );
          continue;
        }

        var effectiveStep = rawStep;
        if (parentCheckpointStep != null && !appliedParentGate) {
          appliedParentGate = true;
          if (!effectiveStep.requiresConfirmation) {
            effectiveStep = effectiveStep.copyWith(
              requiresConfirmation: true,
              confirmationMessage: parentCheckpointStep.confirmationMessage ??
                  parentCheckpointStep.instruction,
            );
          }
        }

        resolved.add(
          ResolvedRecipeStep(
            step: effectiveStep,
            sourceSkillId: current.id,
            sourceSkillName: current.name,
            effectiveParameters: currentParams,
            isFromSubSkill: isFromSubSkill,
          ),
        );
      }
    }

    expand(skill, rootParams, {skill.id}, 0, false, null);

    // Renumber resolved steps sequentially for clear UI & executor guidance.
    final renumbered = <ResolvedRecipeStep>[];
    for (int i = 0; i < resolved.length; i++) {
      final item = resolved[i];
      renumbered.add(
        ResolvedRecipeStep(
          step: item.step.copyWith(stepNumber: i + 1),
          sourceSkillId: item.sourceSkillId,
          sourceSkillName: item.sourceSkillName,
          effectiveParameters: item.effectiveParameters,
          isFromSubSkill: item.isFromSubSkill,
        ),
      );
    }

    return SkillExpansionResult(steps: renumbered, warnings: warnings);
  }

  Map<String, String> _withDefaults(
    CustomSkill skill,
    Map<String, String> provided,
  ) {
    final result = Map<String, String>.from(provided);
    for (final param in skill.parameters) {
      if ((!result.containsKey(param.name) || result[param.name]!.isEmpty) &&
          param.defaultValue != null) {
        result[param.name] = param.defaultValue!;
      }
    }
    return result;
  }

  Map<String, String> _resolveChildParameters({
    required CustomSkill targetSkill,
    required Map<String, String> parentParams,
    required Map<String, String> mappings,
  }) {
    final child = <String, String>{};
    for (final param in targetSkill.parameters) {
      if (parentParams.containsKey(param.name)) {
        child[param.name] = parentParams[param.name]!;
      } else if (param.defaultValue != null) {
        child[param.name] = param.defaultValue!;
      }
    }
    mappings.forEach((childKey, expr) {
      var substituted = expr;
      parentParams.forEach((pKey, pVal) {
        substituted = substituted.replaceAll('{$pKey}', pVal);
      });
      child[childKey] = substituted;
    });
    return child;
  }

  Future<void> resetToDefaults() async {
    _skills = _getDefaultTemplates();
    await _saveAll();
    skillsChangedNotifier.value++;
  }

  Future<void> _saveAll() async {
    if (_skipDiskIoForTest) return;
    try {
      final file = await _localFile;
      final encoded = jsonEncode(_skills.map((s) => s.toJson()).toList());
      await file.writeAsString(encoded, flush: true);
    } catch (_) {
      // Error writing skills
    }
  }

  List<CustomSkill> _getDefaultTemplates() {
    return [
      CustomSkill(
        id: 'whatsapp_send',
        name: 'Send WhatsApp Message',
        description:
            'Opens WhatsApp, searches for a contact, and sends a message with confirmation.',
        icon: 'chat',
        category: 'Messaging',
        triggerKeywords: ['whatsapp', 'message', 'text', 'send whatsapp'],
        isSystemTemplate: true,
        parameters: [
          SkillParameter(
            name: 'recipient',
            description: 'Name of the contact or group to message',
            type: 'string',
            isRequired: true,
          ),
          SkillParameter(
            name: 'message',
            description: 'Text content of the message to send',
            type: 'string',
            isRequired: true,
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open WhatsApp.',
            targetAppPackage: 'com.whatsapp',
            actionTypeHint: SkillActionTypes.openApp,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Click the Search icon or search bar at the top.',
            expectedElementHint: 'Search',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 3,
            instruction: 'Type "{recipient}" into the search bar to locate the contact.',
            actionTypeHint: SkillActionTypes.typeText,
          ),
          RecipeStep(
            stepNumber: 4,
            instruction:
                'Click on "{recipient}" in the search results list to open the conversation.',
            expectedElementHint: '{recipient}',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 5,
            instruction: 'Type "{message}" into the message input field at the bottom.',
            actionTypeHint: SkillActionTypes.typeText,
          ),
          RecipeStep(
            stepNumber: 6,
            instruction: 'Click the Send button to send the message to {recipient}.',
            expectedElementHint: 'Send',
            actionTypeHint: SkillActionTypes.clickText,
            requiresConfirmation: true,
            confirmationMessage: 'Send WhatsApp message "{message}" to {recipient}?',
          ),
        ],
      ),
      CustomSkill(
        id: 'youtube_search',
        name: 'Search & Play YouTube',
        description:
            'Launches YouTube, searches for a topic, and plays the first video.',
        icon: 'play_circle_filled',
        category: 'Media',
        triggerKeywords: ['youtube', 'video', 'watch', 'play'],
        isSystemTemplate: true,
        parameters: [
          SkillParameter(
            name: 'query',
            description: 'Search query or video title to find on YouTube',
            type: 'string',
            isRequired: true,
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open YouTube.',
            targetAppPackage: 'com.google.android.youtube',
            actionTypeHint: SkillActionTypes.openApp,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Click the Search button at the top right.',
            expectedElementHint: 'Search',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 3,
            instruction: 'Type "{query}" into the search field and submit.',
            actionTypeHint: SkillActionTypes.typeText,
          ),
          RecipeStep(
            stepNumber: 4,
            instruction: 'Press enter or click search icon to submit query.',
            actionTypeHint: SkillActionTypes.pressEnter,
          ),
          RecipeStep(
            stepNumber: 5,
            instruction: 'Click on the first video result in the list to start playback.',
            actionTypeHint: SkillActionTypes.clickAt,
          ),
        ],
      ),
      CustomSkill(
        id: 'wifi_toggle',
        name: 'Toggle Wi-Fi Settings',
        description: 'Navigates to Android Settings to turn Wi-Fi on or off.',
        icon: 'wifi',
        category: 'System',
        triggerKeywords: ['wifi', 'wi-fi', 'internet', 'network'],
        isSystemTemplate: true,
        parameters: [
          SkillParameter(
            name: 'state',
            description: 'Desired Wi-Fi state: "on" or "off"',
            type: 'string',
            isRequired: false,
            defaultValue: 'on',
          ),
        ],
        steps: [
          RecipeStep(
            stepNumber: 1,
            instruction: 'Open Settings.',
            targetAppPackage: 'com.android.settings',
            actionTypeHint: SkillActionTypes.openApp,
          ),
          RecipeStep(
            stepNumber: 2,
            instruction: 'Click on Network & internet or Connections.',
            expectedElementHint: 'Network & internet',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 3,
            instruction: 'Click on Internet or Wi-Fi to view the toggle.',
            expectedElementHint: 'Internet',
            actionTypeHint: SkillActionTypes.clickText,
          ),
          RecipeStep(
            stepNumber: 4,
            instruction: 'Toggle the Wi-Fi switch to turn it {state}.',
            actionTypeHint: SkillActionTypes.clickText,
          ),
        ],
      ),
    ];
  }
}
