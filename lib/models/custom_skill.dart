/// Canonical action type vocabulary shared across SkillEditorScreen,
/// LlmComposerService, CustomSkillService, and TaskExecutor.
class SkillActionTypes {
  SkillActionTypes._();

  static const String openApp = 'open_app';
  static const String clickText = 'click_text';
  static const String clickAt = 'click_at';
  static const String typeText = 'type_text';
  static const String pressEnter = 'press_enter';
  static const String scroll = 'scroll';
  static const String swipe = 'swipe';
  static const String pressBack = 'press_back';
  static const String pressHome = 'press_home';
  static const String wait = 'wait';
  static const String useSkill = 'use_skill';
  static const String custom = 'custom';

  static const List<String> canonicalValues = [
    openApp,
    clickText,
    clickAt,
    typeText,
    pressEnter,
    scroll,
    swipe,
    pressBack,
    pressHome,
    wait,
    useSkill,
    custom,
  ];

  static const Map<String, String> _legacyAliases = {
    'launch_app': openApp,
    'openapp': openApp,
    'tap_element': clickText,
    'click': clickText,
    'click_element': clickText,
    'tap_coordinate': clickAt,
    'click_coordinate': clickAt,
    'input_text': typeText,
    'type': typeText,
    'type_on_screen': typeText,
    'press_key': pressEnter,
    'enter': pressEnter,
    'sub_skill': useSkill,
    'skill': useSkill,
    'call_skill': useSkill,
  };

  /// Normalizes legacy or loosely-formatted actionTypeHint values into the
  /// canonical TaskExecutor vocabulary.
  static String? normalize(String? raw) {
    if (raw == null) return null;
    final cleaned = raw.trim().toLowerCase().replaceAll('-', '_').replaceAll(' ', '_');
    if (cleaned.isEmpty) return null;
    if (_legacyAliases.containsKey(cleaned)) {
      return _legacyAliases[cleaned]!;
    }
    if (canonicalValues.contains(cleaned)) {
      return cleaned;
    }
    return custom;
  }

  /// Human-readable label for UI chips and dropdowns.
  static String label(String? raw) {
    switch (normalize(raw)) {
      case openApp:
        return 'Open App';
      case clickText:
        return 'Click Text';
      case clickAt:
        return 'Click Coordinates';
      case typeText:
        return 'Type Text';
      case pressEnter:
        return 'Press Enter';
      case scroll:
        return 'Scroll';
      case swipe:
        return 'Swipe';
      case pressBack:
        return 'Press Back';
      case pressHome:
        return 'Press Home';
      case wait:
        return 'Wait / Delay';
      case useSkill:
        return 'Reuse Skill';
      case custom:
      default:
        return 'Custom SOP';
    }
  }
}

class SkillParameter {
  final String name; // Variable key e.g. 'recipient', 'amount'
  final String description; // Guidance for LLM extraction
  final String type; // 'string', 'number', 'boolean'
  final bool isRequired;
  final String? defaultValue;

  SkillParameter({
    required this.name,
    required this.description,
    this.type = 'string',
    this.isRequired = true,
    this.defaultValue,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'type': type,
        'is_required': isRequired,
        'default_value': defaultValue,
      };

  factory SkillParameter.fromJson(Map<String, dynamic> json) => SkillParameter(
        name: json['name'] as String? ?? '',
        description: json['description'] as String? ?? '',
        type: json['type'] as String? ?? 'string',
        isRequired: json['is_required'] as bool? ?? true,
        defaultValue: json['default_value'] as String?,
      );

  SkillParameter copyWith({
    String? name,
    String? description,
    String? type,
    bool? isRequired,
    String? defaultValue,
    bool clearDefaultValue = false,
  }) {
    return SkillParameter(
      name: name ?? this.name,
      description: description ?? this.description,
      type: type ?? this.type,
      isRequired: isRequired ?? this.isRequired,
      defaultValue: clearDefaultValue ? null : (defaultValue ?? this.defaultValue),
    );
  }
}

class RecipeStep {
  final int stepNumber;
  final String instruction; // SOP step description with optional placeholders like {recipient}
  final String? targetAppPackage; // Optional app package requirement
  final String? expectedElementHint; // Text or view hint on screen
  final String? actionTypeHint; // Canonical SkillActionTypes value
  final bool requiresConfirmation; // Checkpoint gate before execution
  final String? confirmationMessage; // User confirmation prompt
  final String? referencedSkillId; // Optional sub-skill ID for composable reuse
  final Map<String, String> parameterMappings; // Maps parent vars/literals to child skill params

  RecipeStep({
    required this.stepNumber,
    required this.instruction,
    this.targetAppPackage,
    this.expectedElementHint,
    this.actionTypeHint,
    this.requiresConfirmation = false,
    this.confirmationMessage,
    this.referencedSkillId,
    this.parameterMappings = const {},
  });

  bool get isComposableReference =>
      referencedSkillId != null && referencedSkillId!.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
        'step_number': stepNumber,
        'instruction': instruction,
        'target_app_package': targetAppPackage,
        'expected_element_hint': expectedElementHint,
        'action_type_hint': actionTypeHint,
        'requires_confirmation': requiresConfirmation,
        'confirmation_message': confirmationMessage,
        if (referencedSkillId != null && referencedSkillId!.trim().isNotEmpty)
          'referenced_skill_id': referencedSkillId,
        if (parameterMappings.isNotEmpty) 'parameter_mappings': parameterMappings,
      };

  factory RecipeStep.fromJson(Map<String, dynamic> json) {
    final rawRefId = json['referenced_skill_id'] as String?;
    final refId = rawRefId != null && rawRefId.trim().isNotEmpty
        ? rawRefId.trim()
        : null;
    final rawMappings = json['parameter_mappings'];
    final Map<String, String> mappings = {};
    if (rawMappings is Map) {
      rawMappings.forEach((k, v) {
        if (k != null && v != null) {
          mappings[k.toString()] = v.toString();
        }
      });
    }

    final rawAction = json['action_type_hint'] as String?;
    final normalizedAction = SkillActionTypes.normalize(rawAction) ??
        (refId != null ? SkillActionTypes.useSkill : null);

    return RecipeStep(
      stepNumber: json['step_number'] as int? ?? 1,
      instruction: json['instruction'] as String? ?? '',
      targetAppPackage: json['target_app_package'] as String?,
      expectedElementHint: json['expected_element_hint'] as String?,
      actionTypeHint: normalizedAction,
      requiresConfirmation: json['requires_confirmation'] as bool? ?? false,
      confirmationMessage: json['confirmation_message'] as String?,
      referencedSkillId: refId,
      parameterMappings: mappings,
    );
  }

  RecipeStep copyWith({
    int? stepNumber,
    String? instruction,
    String? targetAppPackage,
    bool clearTargetAppPackage = false,
    String? expectedElementHint,
    bool clearExpectedElementHint = false,
    String? actionTypeHint,
    bool clearActionTypeHint = false,
    bool? requiresConfirmation,
    String? confirmationMessage,
    bool clearConfirmationMessage = false,
    String? referencedSkillId,
    bool clearReferencedSkillId = false,
    Map<String, String>? parameterMappings,
  }) {
    return RecipeStep(
      stepNumber: stepNumber ?? this.stepNumber,
      instruction: instruction ?? this.instruction,
      targetAppPackage: clearTargetAppPackage
          ? null
          : (targetAppPackage ?? this.targetAppPackage),
      expectedElementHint: clearExpectedElementHint
          ? null
          : (expectedElementHint ?? this.expectedElementHint),
      actionTypeHint: clearActionTypeHint
          ? null
          : (actionTypeHint ?? this.actionTypeHint),
      requiresConfirmation: requiresConfirmation ?? this.requiresConfirmation,
      confirmationMessage: clearConfirmationMessage
          ? null
          : (confirmationMessage ?? this.confirmationMessage),
      referencedSkillId: clearReferencedSkillId
          ? null
          : (referencedSkillId ?? this.referencedSkillId),
      parameterMappings: parameterMappings ?? this.parameterMappings,
    );
  }
}

class CustomSkill {
  final String id;
  final String name;
  final String description;
  final String icon; // Icon name e.g. 'chat', 'payment', 'settings'
  final String category; // 'Messaging', 'Finance', 'System', 'Social'
  final List<String> triggerKeywords;
  final List<SkillParameter> parameters;
  final List<RecipeStep> steps;
  final bool isEnabled;
  final bool isSystemTemplate;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? draftOfSkillId; // Non-null when stored as an isolated AI candidate copy
  final String? enhancementRationale; // Summary of AI audit/improvements
  final Map<String, dynamic>? previousVersionSnapshot; // One-step rollback backup

  CustomSkill({
    required this.id,
    required this.name,
    required this.description,
    this.icon = 'star',
    this.category = 'General',
    this.triggerKeywords = const [],
    this.parameters = const [],
    this.steps = const [],
    this.isEnabled = true,
    this.isSystemTemplate = false,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.draftOfSkillId,
    this.enhancementRationale,
    this.previousVersionSnapshot,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  bool get isDraft => draftOfSkillId != null && draftOfSkillId!.trim().isNotEmpty;
  bool get hasRollback => previousVersionSnapshot != null;

  Set<String> get referencedSkillIds => steps
      .where((s) => s.isComposableReference)
      .map((s) => s.referencedSkillId!)
      .toSet();

  Map<String, dynamic> toJson({bool includeSnapshot = true}) => {
        'id': id,
        'name': name,
        'description': description,
        'icon': icon,
        'category': category,
        'trigger_keywords': triggerKeywords,
        'parameters': parameters.map((p) => p.toJson()).toList(),
        'steps': steps.map((s) => s.toJson()).toList(),
        'is_enabled': isEnabled,
        'is_system_template': isSystemTemplate,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
        if (draftOfSkillId != null && draftOfSkillId!.trim().isNotEmpty)
          'draft_of_skill_id': draftOfSkillId,
        if (enhancementRationale != null && enhancementRationale!.trim().isNotEmpty)
          'enhancement_rationale': enhancementRationale,
        if (includeSnapshot && previousVersionSnapshot != null)
          'previous_version_snapshot': previousVersionSnapshot,
      };

  factory CustomSkill.fromJson(Map<String, dynamic> json) {
    final rawDraftOf = json['draft_of_skill_id'] as String?;
    final rawRationale = json['enhancement_rationale'] as String?;
    final rawSnapshot = json['previous_version_snapshot'];

    return CustomSkill(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Untitled Skill',
      description: json['description'] as String? ?? '',
      icon: json['icon'] as String? ?? 'star',
      category: json['category'] as String? ?? 'General',
      triggerKeywords: List<String>.from(json['trigger_keywords'] ?? []),
      parameters: (json['parameters'] as List? ?? [])
          .map((p) => SkillParameter.fromJson(p as Map<String, dynamic>))
          .toList(),
      steps: (json['steps'] as List? ?? [])
          .map((s) => RecipeStep.fromJson(s as Map<String, dynamic>))
          .toList(),
      isEnabled: json['is_enabled'] as bool? ?? true,
      isSystemTemplate: json['is_system_template'] as bool? ?? false,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'] as String) ?? DateTime.now()
          : DateTime.now(),
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'] as String) ?? DateTime.now()
          : DateTime.now(),
      draftOfSkillId:
          rawDraftOf != null && rawDraftOf.trim().isNotEmpty ? rawDraftOf : null,
      enhancementRationale:
          rawRationale != null && rawRationale.trim().isNotEmpty ? rawRationale : null,
      previousVersionSnapshot: rawSnapshot is Map
          ? Map<String, dynamic>.from(rawSnapshot)
          : null,
    );
  }

  CustomSkill copyWith({
    String? id,
    String? name,
    String? description,
    String? icon,
    String? category,
    List<String>? triggerKeywords,
    List<SkillParameter>? parameters,
    List<RecipeStep>? steps,
    bool? isEnabled,
    bool? isSystemTemplate,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? draftOfSkillId,
    bool clearDraftOfSkillId = false,
    String? enhancementRationale,
    bool clearEnhancementRationale = false,
    Map<String, dynamic>? previousVersionSnapshot,
    bool clearPreviousVersionSnapshot = false,
  }) {
    return CustomSkill(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      icon: icon ?? this.icon,
      category: category ?? this.category,
      triggerKeywords: triggerKeywords ?? this.triggerKeywords,
      parameters: parameters ?? this.parameters,
      steps: steps ?? this.steps,
      isEnabled: isEnabled ?? this.isEnabled,
      isSystemTemplate: isSystemTemplate ?? this.isSystemTemplate,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
      draftOfSkillId:
          clearDraftOfSkillId ? null : (draftOfSkillId ?? this.draftOfSkillId),
      enhancementRationale: clearEnhancementRationale
          ? null
          : (enhancementRationale ?? this.enhancementRationale),
      previousVersionSnapshot: clearPreviousVersionSnapshot
          ? null
          : (previousVersionSnapshot ?? this.previousVersionSnapshot),
    );
  }
}
