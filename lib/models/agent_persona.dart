import '../utils/json_helpers.dart';

class PersonaMemoryConfig {
  final bool enabled;
  final int maxPromptChars;
  final int maxCoreFacts;
  final int maxEntityProfiles;
  final int maxEpisodes;
  final int condenseThreshold;

  const PersonaMemoryConfig({
    this.enabled = true,
    this.maxPromptChars = 2400,
    this.maxCoreFacts = 25,
    this.maxEntityProfiles = 60,
    this.maxEpisodes = 30,
    this.condenseThreshold = 15,
  });

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'max_prompt_chars': maxPromptChars,
        'max_core_facts': maxCoreFacts,
        'max_entity_profiles': maxEntityProfiles,
        'max_episodes': maxEpisodes,
        'condense_threshold': condenseThreshold,
      };

  factory PersonaMemoryConfig.fromJson(Map<String, dynamic> json) {
    return PersonaMemoryConfig(
      enabled: JsonHelpers.asBool(json['enabled'], fallback: true),
      maxPromptChars:
          JsonHelpers.asInt(json['max_prompt_chars'], fallback: 2400)
              .clamp(400, 12000),
      maxCoreFacts:
          JsonHelpers.asInt(json['max_core_facts'], fallback: 25).clamp(5, 100),
      maxEntityProfiles:
          JsonHelpers.asInt(json['max_entity_profiles'], fallback: 60)
              .clamp(5, 300),
      maxEpisodes:
          JsonHelpers.asInt(json['max_episodes'], fallback: 30).clamp(5, 200),
      condenseThreshold:
          JsonHelpers.asInt(json['condense_threshold'], fallback: 15)
              .clamp(3, 100),
    );
  }

  PersonaMemoryConfig copyWith({
    bool? enabled,
    int? maxPromptChars,
    int? maxCoreFacts,
    int? maxEntityProfiles,
    int? maxEpisodes,
    int? condenseThreshold,
  }) {
    return PersonaMemoryConfig(
      enabled: enabled ?? this.enabled,
      maxPromptChars: maxPromptChars ?? this.maxPromptChars,
      maxCoreFacts: maxCoreFacts ?? this.maxCoreFacts,
      maxEntityProfiles: maxEntityProfiles ?? this.maxEntityProfiles,
      maxEpisodes: maxEpisodes ?? this.maxEpisodes,
      condenseThreshold: condenseThreshold ?? this.condenseThreshold,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PersonaMemoryConfig &&
        other.enabled == enabled &&
        other.maxPromptChars == maxPromptChars &&
        other.maxCoreFacts == maxCoreFacts &&
        other.maxEntityProfiles == maxEntityProfiles &&
        other.maxEpisodes == maxEpisodes &&
        other.condenseThreshold == condenseThreshold;
  }

  @override
  int get hashCode => Object.hash(
        enabled,
        maxPromptChars,
        maxCoreFacts,
        maxEntityProfiles,
        maxEpisodes,
        condenseThreshold,
      );
}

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
  final PersonaMemoryConfig memoryConfig;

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
    this.memoryConfig = const PersonaMemoryConfig(),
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
        'memory_config': memoryConfig.toJson(),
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
    final rawMemoryConfig = json['memory_config'];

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
      memoryConfig: rawMemoryConfig is Map
          ? PersonaMemoryConfig.fromJson(
              Map<String, dynamic>.from(rawMemoryConfig),
            )
          : const PersonaMemoryConfig(),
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
    PersonaMemoryConfig? memoryConfig,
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
      memoryConfig: memoryConfig ?? this.memoryConfig,
    );
  }
}
