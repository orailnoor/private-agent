import 'dart:convert';
import '../utils/json_helpers.dart';
import 'agent_persona.dart';
import 'autonomous_routine.dart';
import 'custom_skill.dart';
import 'persona_memory.dart';

enum ImportConflictAction {
  overwrite,
  clone,
  skip,
}

class TransferBundle {
  static const String currentSchema = 'privateagent_bundle_v1';

  final String schema;
  final DateTime exportedAt;
  final String appVersion;
  final List<CustomSkill> skills;
  final List<AgentPersona> personas;
  final List<AutonomousRoutine> routines;
  final Map<String, PersonaMemoryState> personaMemories;

  TransferBundle({
    this.schema = currentSchema,
    DateTime? exportedAt,
    this.appVersion = '1.0.7',
    this.skills = const [],
    this.personas = const [],
    this.routines = const [],
    this.personaMemories = const {},
  }) : exportedAt = exportedAt ?? DateTime.now();

  int get totalItems => skills.length + personas.length + routines.length;

  Map<String, dynamic> toJson() => {
        'schema': schema,
        'exported_at': exportedAt.toIso8601String(),
        'app_version': appVersion,
        'skills': skills.map((s) => s.toJson(includeSnapshot: false)).toList(),
        'personas':
            personas.map((p) => p.toJson(includeSnapshot: false)).toList(),
        'routines': routines.map((r) => r.toJson()).toList(),
        if (personaMemories.isNotEmpty)
          'persona_memories': {
            for (final entry in personaMemories.entries)
              entry.key: entry.value.toJson(),
          },
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory TransferBundle.fromJson(Map<String, dynamic> json) {
    final schema = JsonHelpers.asOptionalText(json['schema']);
    if (schema != currentSchema) {
      throw FormatException(
        'Unsupported bundle schema "${schema ?? 'missing'}". Expected "$currentSchema".',
      );
    }

    List<T> parseList<T>(
      String key,
      T Function(Map<String, dynamic>) builder,
    ) {
      final raw = json[key];
      if (raw == null) return <T>[];
      if (raw is! List) {
        throw FormatException('Invalid "$key" field: expected a JSON array.');
      }
      return raw
          .map((e) {
            if (e is! Map) {
              throw FormatException(
                'Invalid item in "$key": expected a JSON object.',
              );
            }
            return builder(Map<String, dynamic>.from(e));
          })
          .toList();
    }

    final memories = <String, PersonaMemoryState>{};
    final rawMemories = json['persona_memories'];
    if (rawMemories is Map) {
      rawMemories.forEach((key, val) {
        if (val is Map) {
          final parsed = PersonaMemoryState.fromJson(
            Map<String, dynamic>.from(val),
          );
          final keyId = key.toString().trim();
          final effectiveId = keyId.isNotEmpty ? keyId : parsed.personaId;
          if (effectiveId.isNotEmpty) {
            memories[effectiveId] = parsed.copyWith(personaId: effectiveId);
          }
        }
      });
    } else if (rawMemories is List) {
      for (final item in rawMemories.whereType<Map>()) {
        final parsed = PersonaMemoryState.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (parsed.personaId.isNotEmpty) {
          memories[parsed.personaId] = parsed;
        }
      }
    }

    final exportedAtStr = JsonHelpers.asOptionalText(json['exported_at']);

    return TransferBundle(
      schema: schema!,
      exportedAt: exportedAtStr != null
          ? DateTime.tryParse(exportedAtStr) ?? DateTime.now()
          : DateTime.now(),
      appVersion: JsonHelpers.asOptionalText(json['app_version']) ?? '1.0.7',
      skills: parseList('skills', CustomSkill.fromJson),
      personas: parseList('personas', AgentPersona.fromJson),
      routines: parseList('routines', AutonomousRoutine.fromJson),
      personaMemories: memories,
    );
  }
}

class DependencyResolutionResult {
  final Set<String> directSkillIds;
  final Set<String> directPersonaIds;
  final Set<String> directRoutineIds;
  final Set<String> finalSkillIds;
  final Set<String> finalPersonaIds;
  final Set<String> finalRoutineIds;
  final Map<String, Set<String>> skillRequiredBy;
  final Map<String, Set<String>> personaRequiredBy;

  const DependencyResolutionResult({
    required this.directSkillIds,
    required this.directPersonaIds,
    required this.directRoutineIds,
    required this.finalSkillIds,
    required this.finalPersonaIds,
    required this.finalRoutineIds,
    this.skillRequiredBy = const {},
    this.personaRequiredBy = const {},
  });

  int get totalSelectedCount =>
      finalSkillIds.length + finalPersonaIds.length + finalRoutineIds.length;
}

class ImportItemReview<T> {
  final T item;
  final String id;
  final String title;
  final String subtitle;
  bool isSelected;
  final bool hasConflict;
  final String? conflictReason;
  final T? existingLocalItem;
  final List<String> diffLines;
  final bool isActiveOrCritical;
  ImportConflictAction conflictAction;

  ImportItemReview({
    required this.item,
    required this.id,
    required this.title,
    required this.subtitle,
    this.isSelected = true,
    this.hasConflict = false,
    this.conflictReason,
    this.existingLocalItem,
    this.diffLines = const [],
    this.isActiveOrCritical = false,
    this.conflictAction = ImportConflictAction.clone,
  });

  bool get willBeApplied =>
      isSelected && (!hasConflict || conflictAction != ImportConflictAction.skip);
}

class ImportMissingDependency {
  final String consumerType; // 'skill' | 'persona' | 'routine'
  final String consumerId;
  final String consumerName;
  final String missingType; // 'skill' | 'persona'
  final String missingId;
  final bool availableInBundle;

  const ImportMissingDependency({
    required this.consumerType,
    required this.consumerId,
    required this.consumerName,
    required this.missingType,
    required this.missingId,
    required this.availableInBundle,
  });
}

class ImportReviewPlan {
  final TransferBundle bundle;
  final List<ImportItemReview<CustomSkill>> skillReviews;
  final List<ImportItemReview<AgentPersona>> personaReviews;
  final List<ImportItemReview<AutonomousRoutine>> routineReviews;
  bool overwriteReplacesMemory;

  ImportReviewPlan({
    required this.bundle,
    required this.skillReviews,
    required this.personaReviews,
    required this.routineReviews,
    this.overwriteReplacesMemory = true,
  });

  void applyBulkConflictAction(ImportConflictAction action) {
    for (final r in skillReviews) {
      if (r.hasConflict) {
        r.conflictAction = action;
        r.isSelected = action != ImportConflictAction.skip;
      }
    }
    for (final r in personaReviews) {
      if (r.hasConflict) {
        r.conflictAction = action;
        r.isSelected = action != ImportConflictAction.skip;
      }
    }
    for (final r in routineReviews) {
      if (r.hasConflict) {
        r.conflictAction = action;
        r.isSelected = action != ImportConflictAction.skip;
      }
    }
  }

  void selectNewOnly() {
    for (final r in skillReviews) {
      r.isSelected = !r.hasConflict;
      if (r.hasConflict) r.conflictAction = ImportConflictAction.skip;
    }
    for (final r in personaReviews) {
      r.isSelected = !r.hasConflict;
      if (r.hasConflict) r.conflictAction = ImportConflictAction.skip;
    }
    for (final r in routineReviews) {
      r.isSelected = !r.hasConflict;
      if (r.hasConflict) r.conflictAction = ImportConflictAction.skip;
    }
  }

  int get selectedToImportCount =>
      skillReviews.where((r) => r.willBeApplied).length +
      personaReviews.where((r) => r.willBeApplied).length +
      routineReviews.where((r) => r.willBeApplied).length;
}

class ImportApplyResult {
  final int addedCount;
  final int overwrittenCount;
  final int clonedCount;
  final int skippedCount;
  final bool routinesChanged;

  const ImportApplyResult({
    required this.addedCount,
    required this.overwrittenCount,
    required this.clonedCount,
    required this.skippedCount,
    this.routinesChanged = false,
  });

  int get totalApplied => addedCount + overwrittenCount + clonedCount;
}
