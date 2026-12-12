import '../utils/json_helpers.dart';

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
  static const String notifyUser = 'notify_user';
  static const String askHuman = 'ask_human';
  static const String takePhoto = 'take_photo';
  static const String recordAudio = 'record_audio';
  static const String toggleFlashlight = 'toggle_flashlight';
  static const String takeScreenshot = 'take_screenshot';
  static const String listFiles = 'list_files';
  static const String readFile = 'read_file';
  static const String writeFile = 'write_file';
  static const String deleteFile = 'delete_file';
  static const String queryMedia = 'query_media';
  static const String deliverMedia = 'deliver_media';
  static const String getDeviceStatus = 'get_device_status';
  static const String getLocation = 'get_location';
  static const String clipboardRead = 'clipboard_read';
  static const String clipboardWrite = 'clipboard_write';
  static const String readNotifications = 'read_notifications';
  static const String readSms = 'read_sms';
  static const String readCallLog = 'read_call_log';
  static const String listInstalledApps = 'list_installed_apps';
  static const String searchContact = 'search_contact';
  static const String createContact = 'create_contact';
  static const String setVolume = 'set_volume';
  static const String setBrightness = 'set_brightness';
  static const String setAlarm = 'set_alarm';
  static const String setTimer = 'set_timer';
  static const String toggleWifi = 'toggle_wifi';
  static const String toggleBluetooth = 'toggle_bluetooth';
  static const String setRingerMode = 'set_ringer_mode';
  static const String setDnd = 'set_dnd';
  static const String runAdbCommand = 'run_adb_command';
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
    notifyUser,
    askHuman,
    takePhoto,
    recordAudio,
    toggleFlashlight,
    takeScreenshot,
    listFiles,
    readFile,
    writeFile,
    deleteFile,
    queryMedia,
    deliverMedia,
    getDeviceStatus,
    getLocation,
    clipboardRead,
    clipboardWrite,
    readNotifications,
    readSms,
    readCallLog,
    listInstalledApps,
    searchContact,
    createContact,
    setVolume,
    setBrightness,
    setAlarm,
    setTimer,
    toggleWifi,
    toggleBluetooth,
    setRingerMode,
    setDnd,
    runAdbCommand,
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
    'take_picture': takePhoto,
    'capture_photo': takePhoto,
    'camera': takePhoto,
    'flashlight': toggleFlashlight,
    'torch': toggleFlashlight,
    'device_status': getDeviceStatus,
    'battery': getDeviceStatus,
    'location': getLocation,
    'send_media': deliverMedia,
    'send_file': deliverMedia,
    'share_media': deliverMedia,
    'search_contacts': searchContact,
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
      case notifyUser:
        return 'Notify User';
      case askHuman:
        return 'Ask Human';
      case takePhoto:
        return 'Take Photo';
      case recordAudio:
        return 'Record Audio';
      case toggleFlashlight:
        return 'Flashlight';
      case takeScreenshot:
        return 'Screenshot';
      case listFiles:
        return 'List Files';
      case readFile:
        return 'Read File';
      case writeFile:
        return 'Write File';
      case deleteFile:
        return 'Delete File';
      case queryMedia:
        return 'Query Media';
      case deliverMedia:
        return 'Deliver Media';
      case getDeviceStatus:
        return 'Device Status';
      case getLocation:
        return 'Get Location';
      case clipboardRead:
        return 'Read Clipboard';
      case clipboardWrite:
        return 'Write Clipboard';
      case readNotifications:
        return 'Read Notifications';
      case readSms:
        return 'Read SMS';
      case readCallLog:
        return 'Read Call Log';
      case listInstalledApps:
        return 'Installed Apps';
      case searchContact:
        return 'Search Contact';
      case createContact:
        return 'Create Contact';
      case setVolume:
        return 'Set Volume';
      case setBrightness:
        return 'Set Brightness';
      case setAlarm:
        return 'Set Alarm';
      case setTimer:
        return 'Set Timer';
      case toggleWifi:
        return 'Toggle Wi-Fi';
      case toggleBluetooth:
        return 'Toggle Bluetooth';
      case setRingerMode:
        return 'Ringer Mode';
      case setDnd:
        return 'Do Not Disturb';
      case runAdbCommand:
        return 'ADB Command';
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
        name: JsonHelpers.asString(json['name']) ?? '',
        description: JsonHelpers.asString(json['description']) ?? '',
        type: JsonHelpers.asOptionalText(json['type']) ?? 'string',
        isRequired: JsonHelpers.asBool(json['is_required'], fallback: true),
        defaultValue: JsonHelpers.asString(json['default_value']),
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
    final refId = JsonHelpers.asOptionalText(json['referenced_skill_id']);
    final rawMappings = json['parameter_mappings'];
    final Map<String, String> mappings = {};
    if (rawMappings is Map) {
      rawMappings.forEach((k, v) {
        if (k != null && v != null) {
          mappings[k.toString()] = v.toString();
        }
      });
    }

    final rawAction = JsonHelpers.asOptionalText(json['action_type_hint']);
    final normalizedAction = SkillActionTypes.normalize(rawAction) ??
        (refId != null ? SkillActionTypes.useSkill : null);

    return RecipeStep(
      stepNumber: JsonHelpers.asInt(json['step_number'], fallback: 1),
      instruction: JsonHelpers.asString(json['instruction']) ?? '',
      targetAppPackage: JsonHelpers.asOptionalText(json['target_app_package']),
      expectedElementHint:
          JsonHelpers.asOptionalText(json['expected_element_hint']),
      actionTypeHint: normalizedAction,
      requiresConfirmation:
          JsonHelpers.asBool(json['requires_confirmation'], fallback: false),
      confirmationMessage:
          JsonHelpers.asOptionalText(json['confirmation_message']),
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
    final rawDraftOf = JsonHelpers.asOptionalText(json['draft_of_skill_id']);
    final rawRationale =
        JsonHelpers.asTextBlock(json['enhancement_rationale']);
    final rawSnapshot = json['previous_version_snapshot'];
    final createdAtStr = JsonHelpers.asOptionalText(json['created_at']);
    final updatedAtStr = JsonHelpers.asOptionalText(json['updated_at']);

    return CustomSkill(
      id: JsonHelpers.asOptionalText(json['id']) ??
          'skill_${DateTime.now().millisecondsSinceEpoch}',
      name: JsonHelpers.asOptionalText(json['name']) ?? 'Untitled Skill',
      description: JsonHelpers.asString(json['description']) ?? '',
      icon: JsonHelpers.asOptionalText(json['icon']) ?? 'star',
      category: JsonHelpers.asOptionalText(json['category']) ?? 'General',
      triggerKeywords: JsonHelpers.asStringList(json['trigger_keywords']),
      parameters: (json['parameters'] is List
              ? (json['parameters'] as List)
              : const [])
          .whereType<Map>()
          .map((p) => SkillParameter.fromJson(Map<String, dynamic>.from(p)))
          .toList(),
      steps: (json['steps'] is List ? (json['steps'] as List) : const [])
          .whereType<Map>()
          .map((s) => RecipeStep.fromJson(Map<String, dynamic>.from(s)))
          .toList(),
      isEnabled: JsonHelpers.asBool(json['is_enabled'], fallback: true),
      isSystemTemplate:
          JsonHelpers.asBool(json['is_system_template'], fallback: false),
      createdAt: createdAtStr != null
          ? DateTime.tryParse(createdAtStr) ?? DateTime.now()
          : DateTime.now(),
      updatedAt: updatedAtStr != null
          ? DateTime.tryParse(updatedAtStr) ?? DateTime.now()
          : DateTime.now(),
      draftOfSkillId: rawDraftOf,
      enhancementRationale: rawRationale,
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
