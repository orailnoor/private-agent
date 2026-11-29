import '../utils/json_helpers.dart';

class AgentPersona {
  final String id;
  final String name; // e.g. "Personal Assistant", "Finance Agent"
  final String description; // Short overview
  final String avatarIcon; // Material icon key e.g. 'smart_toy', 'account_balance', 'chat'
  final String systemPromptModifier; // Specialized instructions for this persona
  final List<String> assignedSkillIds; // Subset of custom skill IDs scoped to this persona
  final bool isDefault;
  final double? temperatureOverride;
  final String? draftOfPersonaId; // Non-null when stored as an isolated AI candidate copy
  final String? enhancementRationale; // Summary of AI audit/improvements
  final Map<String, dynamic>? previousVersionSnapshot; // One-step rollback backup

  AgentPersona({
    required this.id,
    required this.name,
    required this.description,
    this.avatarIcon = 'smart_toy',
    this.systemPromptModifier = '',
    this.assignedSkillIds = const [],
    this.isDefault = false,
    this.temperatureOverride,
    this.draftOfPersonaId,
    this.enhancementRationale,
    this.previousVersionSnapshot,
  });

  bool get isDraft =>
      draftOfPersonaId != null && draftOfPersonaId!.trim().isNotEmpty;
  bool get hasRollback => previousVersionSnapshot != null;

  Map<String, dynamic> toJson({bool includeSnapshot = true}) => {
        'id': id,
        'name': name,
        'description': description,
        'avatar_icon': avatarIcon,
        'system_prompt_modifier': systemPromptModifier,
        'assigned_skill_ids': assignedSkillIds,
        'is_default': isDefault,
        'temperature_override': temperatureOverride,
        if (draftOfPersonaId != null && draftOfPersonaId!.trim().isNotEmpty)
          'draft_of_persona_id': draftOfPersonaId,
        if (enhancementRationale != null &&
            enhancementRationale!.trim().isNotEmpty)
          'enhancement_rationale': enhancementRationale,
        if (includeSnapshot && previousVersionSnapshot != null)
          'previous_version_snapshot': previousVersionSnapshot,
      };

  factory AgentPersona.fromJson(Map<String, dynamic> json) {
    final rawDraftOf = JsonHelpers.asOptionalText(json['draft_of_persona_id']);
    final rawRationale =
        JsonHelpers.asTextBlock(json['enhancement_rationale']);
    final rawSnapshot = json['previous_version_snapshot'];

    return AgentPersona(
      id: JsonHelpers.asOptionalText(json['id']) ??
          'persona_${DateTime.now().millisecondsSinceEpoch}',
      name: JsonHelpers.asOptionalText(json['name']) ?? 'Agent',
      description: JsonHelpers.asString(json['description']) ?? '',
      avatarIcon:
          JsonHelpers.asOptionalText(json['avatar_icon']) ?? 'smart_toy',
      systemPromptModifier:
          JsonHelpers.asString(json['system_prompt_modifier']) ?? '',
      assignedSkillIds:
          JsonHelpers.asStringList(json['assigned_skill_ids']),
      isDefault: JsonHelpers.asBool(json['is_default'], fallback: false),
      temperatureOverride: JsonHelpers.asDouble(json['temperature_override']),
      draftOfPersonaId: rawDraftOf,
      enhancementRationale: rawRationale,
      previousVersionSnapshot: rawSnapshot is Map
          ? Map<String, dynamic>.from(rawSnapshot)
          : null,
    );
  }

  AgentPersona copyWith({
    String? id,
    String? name,
    String? description,
    String? avatarIcon,
    String? systemPromptModifier,
    List<String>? assignedSkillIds,
    bool? isDefault,
    double? temperatureOverride,
    bool clearTemperatureOverride = false,
    String? draftOfPersonaId,
    bool clearDraftOfPersonaId = false,
    String? enhancementRationale,
    bool clearEnhancementRationale = false,
    Map<String, dynamic>? previousVersionSnapshot,
    bool clearPreviousVersionSnapshot = false,
  }) {
    return AgentPersona(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      avatarIcon: avatarIcon ?? this.avatarIcon,
      systemPromptModifier: systemPromptModifier ?? this.systemPromptModifier,
      assignedSkillIds: assignedSkillIds ?? this.assignedSkillIds,
      isDefault: isDefault ?? this.isDefault,
      temperatureOverride: clearTemperatureOverride
          ? null
          : (temperatureOverride ?? this.temperatureOverride),
      draftOfPersonaId: clearDraftOfPersonaId
          ? null
          : (draftOfPersonaId ?? this.draftOfPersonaId),
      enhancementRationale: clearEnhancementRationale
          ? null
          : (enhancementRationale ?? this.enhancementRationale),
      previousVersionSnapshot: clearPreviousVersionSnapshot
          ? null
          : (previousVersionSnapshot ?? this.previousVersionSnapshot),
    );
  }
}
