import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/agent_persona.dart';
import 'hardware_settings_service.dart';
import 'persona_memory_service.dart';

class PersonaService {
  static final PersonaService _instance = PersonaService._internal();
  factory PersonaService() => _instance;
  PersonaService._internal();

  List<AgentPersona> _personas = [];
  String _activePersonaId = 'general_assistant';
  bool _isAutoPersonaMode = true;
  bool _isLoaded = false;
  bool _skipDiskIoForTest = false;
  Future<Directory> Function()? _directoryProvider;

  final ValueNotifier<AgentPersona?> activePersonaNotifier = ValueNotifier(null);
  final ValueNotifier<bool> autoPersonaModeNotifier = ValueNotifier(true);
  final ValueNotifier<int> personasChangedNotifier = ValueNotifier(0);

  bool get isAutoPersonaMode => _isAutoPersonaMode;

  @visibleForTesting
  void configureForTest({
    List<AgentPersona>? initialPersonas,
    String activePersonaId = 'general_assistant',
    bool isAutoPersonaMode = true,
    Future<Directory> Function()? directoryProvider,
    bool skipDiskIo = false,
  }) {
    _personas = initialPersonas != null ? List.from(initialPersonas) : [];
    _activePersonaId = activePersonaId;
    _isAutoPersonaMode = isAutoPersonaMode;
    _directoryProvider = directoryProvider;
    _skipDiskIoForTest = skipDiskIo;
    _isLoaded = true;
    autoPersonaModeNotifier.value = isAutoPersonaMode;
    _updateActiveNotifier();
    personasChangedNotifier.value++;
  }

  Future<File> get _localFile async {
    final directory = _directoryProvider != null
        ? await _directoryProvider!()
        : await getApplicationDocumentsDirectory();
    return File('${directory.path}/personas.json');
  }

  Future<void> init() async {
    if (_isLoaded) return;
    final prefs = await SharedPreferences.getInstance();
    _activePersonaId = prefs.getString('active_persona_id') ?? 'general_assistant';
    _isAutoPersonaMode = prefs.getBool('auto_persona_mode') ?? true;
    autoPersonaModeNotifier.value = _isAutoPersonaMode;

    try {
      final file = await _localFile;
      if (await file.exists()) {
        final content = await file.readAsString();
        if (content.trim().isNotEmpty) {
          final decoded = jsonDecode(content) as List;
          _personas = decoded
              .map((item) => AgentPersona.fromJson(item as Map<String, dynamic>))
              .toList();
        }
      }
    } catch (_) {}

    if (_personas.isEmpty) {
      _personas = _getDefaultPersonas();
      await _saveAll();
    } else {
      await syncDefaultPersonaSkillLinks();
    }

    _updateActiveNotifier();
    personasChangedNotifier.value++;
    _isLoaded = true;
  }

  /// Additively links newly introduced built-in skills onto matching default
  /// personas when upgrading existing installs, skipping dismissed skills.
  Future<void> syncDefaultPersonaSkillLinks({
    HardwareSettingsService? settings,
  }) async {
    final hw = settings ?? HardwareSettingsService();
    await hw.init();
    if (hw.syncedPersonaVersion >=
        HardwareSettingsService.currentBuiltinCatalogVersion) {
      return;
    }

    final dismissed = hw.dismissedBuiltinSkillIds;
    const personaDefaults = <String, List<String>>{
      'general_assistant': [
        'whatsapp_send',
        'youtube_search',
        'wifi_toggle',
        'capture_and_share_photo',
        'save_note_to_file',
        'find_and_share_file',
        'device_health_check',
        'read_unread_notifications',
        'record_and_share_audio',
        'toggle_flashlight',
        'share_current_location',
      ],
      'messaging_specialist': [
        'whatsapp_send',
        'read_unread_notifications',
        'find_and_share_file',
      ],
      'device_operator': [
        'wifi_toggle',
        'device_health_check',
        'toggle_flashlight',
        'save_note_to_file',
        'share_current_location',
      ],
      'media_agent': [
        'youtube_search',
        'capture_and_share_photo',
        'find_and_share_file',
        'record_and_share_audio',
      ],
    };

    var changed = false;
    for (int i = 0; i < _personas.length; i++) {
      final p = _personas[i];
      if (p.isDraft) continue;
      final additions = personaDefaults[p.id];
      if (additions == null) continue;
      final merged = List<String>.from(p.assignedSkillIds);
      for (final skillId in additions) {
        if (!dismissed.contains(skillId) && !merged.contains(skillId)) {
          merged.add(skillId);
          changed = true;
        }
      }
      if (merged.length != p.assignedSkillIds.length) {
        _personas[i] = p.copyWith(assignedSkillIds: merged);
      }
    }

    if (changed) {
      await _saveAll();
      _updateActiveNotifier();
      personasChangedNotifier.value++;
    }
    await hw.setSyncedPersonaVersion(
      HardwareSettingsService.currentBuiltinCatalogVersion,
    );
  }

  List<AgentPersona> getAllPersonas({bool includeDrafts = false}) {
    if (includeDrafts) return List.unmodifiable(_personas);
    return List.unmodifiable(_personas.where((p) => !p.isDraft));
  }

  List<AgentPersona> getDraftPersonas() {
    return List.unmodifiable(_personas.where((p) => p.isDraft));
  }

  AgentPersona? getDraftForPersona(String parentPersonaId) {
    for (final persona in _personas) {
      if (persona.draftOfPersonaId == parentPersonaId) return persona;
    }
    return null;
  }

  AgentPersona? getPersonaById(String id) {
    for (final p in _personas) {
      if (p.id == id) return p;
    }
    return null;
  }

  AgentPersona getActivePersona() {
    if (_isAutoPersonaMode) {
      return getDefaultFallbackPersona();
    }
    final live = getAllPersonas();
    for (final p in live) {
      if (p.id == _activePersonaId) return p;
    }
    return live.isNotEmpty ? live.first : _getDefaultPersonas().first;
  }

  AgentPersona getDefaultFallbackPersona() {
    final live = getAllPersonas();
    for (final p in live) {
      if (p.isDefault) return p;
    }
    for (final p in live) {
      if (p.id == 'general_assistant') return p;
    }
    return live.isNotEmpty ? live.first : _getDefaultPersonas().first;
  }

  AgentPersona? findPersonaByQuery(String query) {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) return null;
    final live = getAllPersonas();
    for (final p in live) {
      if (p.id.toLowerCase() == clean) return p;
    }
    for (final p in live) {
      if (p.name.trim().toLowerCase() == clean) return p;
    }
    for (final p in live) {
      if (p.name.toLowerCase().contains(clean) ||
          p.id.toLowerCase().contains(clean)) {
        return p;
      }
    }
    return null;
  }

  Future<void> setAutoPersonaMode(bool enabled) async {
    _isAutoPersonaMode = enabled;
    if (!_skipDiskIoForTest) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_persona_mode', enabled);
    }
    autoPersonaModeNotifier.value = enabled;
    _updateActiveNotifier();
    personasChangedNotifier.value++;
  }

  Future<void> pinPersona(String id) async {
    if (_personas.any((p) => p.id == id && !p.isDraft)) {
      _activePersonaId = id;
      _isAutoPersonaMode = false;
      if (!_skipDiskIoForTest) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('active_persona_id', id);
        await prefs.setBool('auto_persona_mode', false);
      }
      autoPersonaModeNotifier.value = false;
      _updateActiveNotifier();
      personasChangedNotifier.value++;
    }
  }

  Future<void> setActivePersona(String id) async {
    if (_personas.any((p) => p.id == id && !p.isDraft)) {
      _activePersonaId = id;
      if (!_skipDiskIoForTest) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('active_persona_id', id);
      }
      _updateActiveNotifier();
    }
  }

  Future<void> savePersona(AgentPersona persona) async {
    final index = _personas.indexWhere((p) => p.id == persona.id);
    if (index >= 0) {
      _personas[index] = persona;
    } else {
      _personas.add(persona);
    }
    await _saveAll();
    if (_activePersonaId == persona.id) {
      _updateActiveNotifier();
    }
    personasChangedNotifier.value++;
  }

  Future<AgentPersona> saveDraft(AgentPersona draft) async {
    final parentId = draft.draftOfPersonaId;
    if (parentId != null && parentId.isNotEmpty) {
      _personas.removeWhere(
        (p) => p.isDraft && p.draftOfPersonaId == parentId && p.id != draft.id,
      );
    }
    final index = _personas.indexWhere((p) => p.id == draft.id);
    if (index >= 0) {
      _personas[index] = draft;
    } else {
      _personas.add(draft);
    }
    await _saveAll();
    personasChangedNotifier.value++;
    return draft;
  }

  Future<AgentPersona?> promoteDraft(String draftId) async {
    final draft = getPersonaById(draftId);
    if (draft == null) return null;

    final parentId = draft.draftOfPersonaId;
    final parentIndex =
        parentId != null ? _personas.indexWhere((p) => p.id == parentId) : -1;

    if (parentIndex < 0) {
      final standalone = draft.copyWith(clearDraftOfPersonaId: true);
      await savePersona(standalone);
      return standalone;
    }

    final original = _personas[parentIndex];
    final snapshot = original.toJson(includeSnapshot: false);

    final promoted = draft.copyWith(
      id: original.id,
      isDefault: original.isDefault,
      clearDraftOfPersonaId: true,
      previousVersionSnapshot: snapshot,
    );

    _personas[parentIndex] = promoted;
    _personas.removeWhere((p) => p.id == draftId);
    await _saveAll();
    if (_activePersonaId == original.id) {
      _updateActiveNotifier();
    }
    personasChangedNotifier.value++;
    return promoted;
  }

  Future<AgentPersona?> promoteDraftAsNew(
    String draftId, {
    String? customName,
  }) async {
    final draft = getPersonaById(draftId);
    if (draft == null) return null;

    final created = draft.copyWith(
      id: 'persona_${DateTime.now().microsecondsSinceEpoch}',
      name: customName ?? draft.name.replaceAll(RegExp(r'\s*\(AI Draft\)$'), ''),
      isDefault: false,
      clearDraftOfPersonaId: true,
      clearPreviousVersionSnapshot: true,
    );

    _personas.removeWhere((p) => p.id == draftId);
    _personas.add(created);
    await _saveAll();
    personasChangedNotifier.value++;
    return created;
  }

  Future<AgentPersona?> rollbackPersona(String personaId) async {
    final index = _personas.indexWhere((p) => p.id == personaId);
    if (index < 0) return null;

    final current = _personas[index];
    final snapshot = current.previousVersionSnapshot;
    if (snapshot == null) return null;

    final restored = AgentPersona.fromJson(snapshot).copyWith(
      id: current.id,
      isDefault: current.isDefault,
      clearDraftOfPersonaId: true,
      clearPreviousVersionSnapshot: true,
    );

    _personas[index] = restored;
    await _saveAll();
    if (_activePersonaId == personaId) {
      _updateActiveNotifier();
    }
    personasChangedNotifier.value++;
    return restored;
  }

  Future<void> discardDraft(String draftId) async {
    _personas.removeWhere((p) => p.id == draftId && p.isDraft);
    await _saveAll();
    personasChangedNotifier.value++;
  }

  /// Ensures a newly created or saved-as-copy skill is immediately usable by the
  /// default persona (and matching specialist persona, e.g. Messaging Agent).
  Future<void> assignSkillToDefaultAndMatchingPersonas(
    String skillId, {
    String category = '',
  }) async {
    if (skillId.trim().isEmpty) return;
    await init();

    final normalizedCategory = category.trim().toLowerCase();
    final targetIds = <String>{
      getDefaultFallbackPersona().id,
      'general_assistant',
      if (!isAutoPersonaMode) _activePersonaId,
      if (normalizedCategory == 'messaging') 'messaging_specialist',
      if (normalizedCategory == 'media') 'media_agent',
      if (normalizedCategory == 'system') 'device_operator',
    };

    var changed = false;
    for (int i = 0; i < _personas.length; i++) {
      final p = _personas[i];
      if (p.isDraft || !targetIds.contains(p.id)) continue;
      if (!p.assignedSkillIds.contains(skillId)) {
        _personas[i] = p.copyWith(
          assignedSkillIds: [...p.assignedSkillIds, skillId],
        );
        changed = true;
      }
    }

    if (changed) {
      await _saveAll();
      _updateActiveNotifier();
      personasChangedNotifier.value++;
    }
  }

  Future<void> removeSkillReferences(String skillId) async {
    var changed = false;
    for (int i = 0; i < _personas.length; i++) {
      final p = _personas[i];
      if (p.assignedSkillIds.contains(skillId)) {
        _personas[i] = p.copyWith(
          assignedSkillIds:
              p.assignedSkillIds.where((id) => id != skillId).toList(),
        );
        changed = true;
      }
    }
    if (changed) {
      await _saveAll();
      _updateActiveNotifier();
      personasChangedNotifier.value++;
    }
  }

  Future<void> applyImportedPersonas(List<AgentPersona> importedPersonas) async {
    for (final persona in importedPersonas) {
      final cleanPersona = persona.copyWith(
        clearDraftOfPersonaId: true,
        clearPreviousVersionSnapshot: true,
      );
      final idx = _personas.indexWhere((p) => p.id == cleanPersona.id);
      if (idx >= 0) {
        _personas[idx] = cleanPersona;
      } else {
        _personas.add(cleanPersona);
      }
    }
    await _saveAll();
    _updateActiveNotifier();
    personasChangedNotifier.value++;
  }

  Future<void> deletePersona(String id) async {
    final liveCount = getAllPersonas().length;
    final target = getPersonaById(id);
    if (target != null && !target.isDraft && liveCount <= 1) {
      return; // Prevent deleting the last active persona
    }
    _personas.removeWhere((p) => p.id == id || p.draftOfPersonaId == id);
    if (target != null && !target.isDraft) {
      await PersonaMemoryService().deleteMemoryForPersona(id);
    }
    if (_activePersonaId == id) {
      final remaining = getAllPersonas();
      if (remaining.isNotEmpty) {
        _activePersonaId = remaining.first.id;
        if (!_skipDiskIoForTest) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('active_persona_id', _activePersonaId);
        }
      }
    }
    await _saveAll();
    _updateActiveNotifier();
    personasChangedNotifier.value++;
  }

  void _updateActiveNotifier() {
    activePersonaNotifier.value = getActivePersona();
  }

  Future<void> resetToDefaults() async {
    final previousIds = _personas.where((p) => !p.isDraft).map((p) => p.id).toList();
    _personas = _getDefaultPersonas();
    for (final oldId in previousIds) {
      await PersonaMemoryService().deleteMemoryForPersona(oldId);
    }
    _activePersonaId = _personas.first.id;
    if (!_skipDiskIoForTest) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('active_persona_id', _activePersonaId);
    }
    await _saveAll();
    _updateActiveNotifier();
    personasChangedNotifier.value++;
  }

  Future<void> _saveAll() async {
    if (_skipDiskIoForTest) return;
    try {
      final file = await _localFile;
      final encoded = jsonEncode(_personas.map((p) => p.toJson()).toList());
      await file.writeAsString(encoded, flush: true);
    } catch (_) {}
  }

  List<AgentPersona> _getDefaultPersonas() {
    return [
      AgentPersona(
        id: 'general_assistant',
        name: 'General Assistant',
        description:
            'Omni-purpose phone automation and conversation assistant with all skills enabled.',
        avatarIcon: 'smart_toy',
        systemPromptModifier:
            'You are an all-around Android automation assistant. Maintain clear and helpful reasoning.',
        assignedSkillIds: [
          'whatsapp_send',
          'youtube_search',
          'wifi_toggle',
          'capture_and_share_photo',
          'save_note_to_file',
          'find_and_share_file',
          'device_health_check',
          'read_unread_notifications',
          'record_and_share_audio',
          'toggle_flashlight',
          'share_current_location',
        ],
        isDefault: true,
      ),
      AgentPersona(
        id: 'messaging_specialist',
        name: 'Messaging Agent',
        description:
            'Focused exclusively on messaging, chats, contacts, calls, and email communications.',
        avatarIcon: 'chat',
        systemPromptModifier:
            'You are a messaging specialist. Prioritize communication accuracy and always verify recipient contact names carefully before sending.',
        assignedSkillIds: [
          'whatsapp_send',
          'read_unread_notifications',
          'find_and_share_file',
        ],
      ),
      AgentPersona(
        id: 'device_operator',
        name: 'Device Operator',
        description:
            'Expert in system settings, Wi-Fi, Bluetooth, volume, alarms, hardware sensors, files, and OS controls.',
        avatarIcon: 'settings_suggest',
        systemPromptModifier:
            'You are a device settings operator. Execute system and hardware operations concisely and confirm status changes cleanly.',
        assignedSkillIds: [
          'wifi_toggle',
          'device_health_check',
          'toggle_flashlight',
          'save_note_to_file',
          'share_current_location',
        ],
      ),
      AgentPersona(
        id: 'media_agent',
        name: 'Media & Entertainment',
        description:
            'Specialized in camera capture, audio clips, media files, YouTube, and playback.',
        avatarIcon: 'play_circle_filled',
        systemPromptModifier:
            'You are a media and camera assistant. Help capture, locate, and deliver photos, audio, videos, and files efficiently.',
        assignedSkillIds: [
          'youtube_search',
          'capture_and_share_photo',
          'find_and_share_file',
          'record_and_share_audio',
        ],
      ),
    ];
  }
}
