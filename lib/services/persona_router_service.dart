import 'dart:convert';
import 'dart:developer' as developer;
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/custom_skill.dart';
import '../utils/json_helpers.dart';
import 'ai_service.dart';
import 'custom_skill_service.dart';
import 'persona_service.dart';
import 'routine_service.dart';

enum EcosystemIntentType {
  routine,
  skillOrTask,
  directAction,
  mediaShare,
  chat,
}

class PersonaRoutingDecision {
  final AgentPersona persona;
  final bool wasAutoSelected;
  final double confidence;
  final String rationale;
  final EcosystemIntentType intentType;
  final String? matchedRoutineId;
  final String? routineAction; // 'run' | 'enable' | 'disable'
  final String effectiveQuery;
  final bool isTrivialChat;

  const PersonaRoutingDecision({
    required this.persona,
    required this.wasAutoSelected,
    this.confidence = 1.0,
    this.rationale = '',
    this.intentType = EcosystemIntentType.chat,
    this.matchedRoutineId,
    this.routineAction,
    required this.effectiveQuery,
    this.isTrivialChat = false,
  });
}

class PersonaRouterService {
  final AiService _aiService;
  final PersonaService _personaService;
  final CustomSkillService _skillService;
  final RoutineService _routineService;

  PersonaRouterService(
    this._aiService, {
    PersonaService? personaService,
    CustomSkillService? skillService,
    RoutineService? routineService,
  })  : _personaService = personaService ?? PersonaService(),
        _skillService = skillService ?? CustomSkillService(),
        _routineService = routineService ?? RoutineService();

  /// Resolves the best [AgentPersona] and ecosystem intent for [userInput].
  /// Supports explicit mentions (`@Persona ...`, `/persona <name> ...`, `"using <Persona> ..."`),
  /// pinned manual persona mode, fast-path trivial greetings, and LLM-driven catalog routing.
  Future<PersonaRoutingDecision> resolveRequest(
    String userInput, {
    bool forceAuto = false,
  }) async {
    final trimmed = userInput.trim();
    final livePersonas = _personaService.getAllPersonas();
    final fallbackPersona = _personaService.getDefaultFallbackPersona();
    final enabledSkills = _skillService.getAllSkills(
      includeDisabled: false,
      includeDrafts: false,
    );
    final routines = _routineService.getAllRoutines();

    if (livePersonas.isEmpty) {
      return PersonaRoutingDecision(
        persona: fallbackPersona,
        wasAutoSelected: false,
        rationale: 'Default fallback persona',
        effectiveQuery: trimmed,
      );
    }

    // 1. Explicit persona override syntax in user message
    final explicit = extractExplicitPersona(trimmed, livePersonas);
    if (explicit != null) {
      return PersonaRoutingDecision(
        persona: explicit.persona,
        wasAutoSelected: false,
        confidence: 1.0,
        rationale: 'Explicitly specified "${explicit.persona.name}"',
        intentType: _heuristicIntentType(explicit.cleanedQuery),
        effectiveQuery: explicit.cleanedQuery.isEmpty ? trimmed : explicit.cleanedQuery,
      );
    }

    // 2. Respect manual persona pin if Auto mode is disabled
    if (!forceAuto && !_personaService.isAutoPersonaMode) {
      final pinned = _personaService.getActivePersona();
      return PersonaRoutingDecision(
        persona: pinned,
        wasAutoSelected: false,
        confidence: 1.0,
        rationale: 'Pinned persona "${pinned.name}"',
        intentType: _heuristicIntentType(trimmed),
        effectiveQuery: trimmed,
      );
    }

    // 3. Fast-path trivial greetings/acknowledgements -> default General persona
    if (_isTrivialGreeting(trimmed)) {
      return PersonaRoutingDecision(
        persona: fallbackPersona,
        wasAutoSelected: true,
        confidence: 0.95,
        rationale: 'General conversation greeting',
        intentType: EcosystemIntentType.chat,
        effectiveQuery: trimmed,
        isTrivialChat: true,
      );
    }

    // 4. LLM-assisted ecosystem & persona determination
    if (_aiService.isConfigured) {
      try {
        final llmDecision = await _routeWithLlm(
          trimmed,
          livePersonas: livePersonas,
          fallbackPersona: fallbackPersona,
          enabledSkills: enabledSkills,
          routines: routines,
        );
        if (llmDecision != null) {
          return llmDecision;
        }
      } catch (e) {
        developer.log(
          'PersonaRouterService LLM fallback: $e',
          name: 'PersonaRouter',
        );
      }
    }

    // 5. Deterministic keyword fallback if offline or LLM call fails
    return _heuristicFallback(
      trimmed,
      livePersonas: livePersonas,
      fallbackPersona: fallbackPersona,
      enabledSkills: enabledSkills,
      routines: routines,
    );
  }

  /// Extracts an explicit persona prefix or phrase if present.
  static ({AgentPersona persona, String cleanedQuery})? extractExplicitPersona(
    String input,
    List<AgentPersona> personas,
  ) {
    final trimmed = input.trim();
    if (trimmed.isEmpty || personas.isEmpty) return null;

    final sorted = List<AgentPersona>.from(personas)
      ..sort((a, b) => b.name.length.compareTo(a.name.length));

    // Check `@PersonaName ...` or `@persona_id ...`
    if (trimmed.startsWith('@')) {
      final afterAt = trimmed.substring(1).trimLeft();
      for (final p in sorted) {
        final candidates = [p.name, p.id];
        for (final cand in candidates) {
          final lowerCand = cand.toLowerCase();
          if (afterAt.toLowerCase().startsWith(lowerCand)) {
            final rest = afterAt.substring(cand.length).trim();
            final cleaned = rest.replaceFirst(RegExp(r'^[,:\-]\s*'), '').trim();
            return (persona: p, cleanedQuery: cleaned);
          }
        }
      }
    }

    // Check phrases like "use <Persona> to ...", "using <Persona>: ...", "as <Persona>, ..."
    final phraseMatch = RegExp(
      r'^(?:use|using|with|as|switch to)\s+(?:the\s+)?(.+?)(?:\s+persona)?(?:\s+to\s+|\s*[:,\-]\s*)(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (phraseMatch != null) {
      final candidateName = phraseMatch.group(1)!.trim().toLowerCase();
      final body = phraseMatch.group(2)!.trim();
      for (final p in sorted) {
        if (p.name.toLowerCase() == candidateName ||
            p.id.toLowerCase() == candidateName) {
          return (persona: p, cleanedQuery: body);
        }
      }
    }

    return null;
  }

  Future<PersonaRoutingDecision?> _routeWithLlm(
    String query, {
    required List<AgentPersona> livePersonas,
    required AgentPersona fallbackPersona,
    required List<CustomSkill> enabledSkills,
    required List<AutonomousRoutine> routines,
  }) async {
    final skillMap = {for (final s in enabledSkills) s.id: s};
    final personaCatalog = livePersonas.map((p) {
      final scopedSummaries = p.assignedSkillIds
          .map((id) => skillMap[id])
          .whereType<CustomSkill>()
          .map((s) => '${s.name} (${s.triggerKeywords.take(4).join(', ')})')
          .toList();
      return {
        'id': p.id,
        'name': p.name,
        'description': p.description,
        'is_default_fallback': p.id == fallbackPersona.id,
        'scoped_skills': scopedSummaries,
      };
    }).toList();

    final routineCatalog = routines
        .map((r) => {
              'id': r.id,
              'name': r.name,
              'description': r.description,
              'persona_id': r.personaId,
              'is_enabled': r.isEnabled,
            })
        .toList();

    const systemPrompt = '''
You are an intelligent Persona & App Ecosystem Router for PrivateAgent (an Android AI assistant).
Given a user's request and the catalog of available Personas (with their scoped Custom Skills) and Autonomous Routines, determine:
1. Which persona_id is best suited to handle this request. Fall back to the default general persona if the request is general conversation or ambiguous.
2. What intent_type applies:
   - "routine": User explicitly wants to trigger, run, enable, or disable one of the configured Autonomous Routines.
   - "media_share": User asks to take a photo/selfie, record audio, capture a screenshot, or send/share a photo, video, audio clip, or file from their device.
   - "skill_or_task": Request needs multi-step automation, filesystem read/write/list, notifications/SMS/call-log inspection, device status/location check, or one of the persona's Custom Skills.
   - "direct_action": Simple single-step action (open app, call, SMS, alarm, volume, brightness, flashlight toggle, Wi-Fi/Bluetooth/ringer/DND, clipboard, lock screen).
   - "chat": Pure conversational question, advice, or Q&A.
3. If intent_type is "routine", identify matched_routine_id and routine_action ("run" | "enable" | "disable").

Respond with ONLY a JSON object:
{
  "persona_id": "id_from_catalog",
  "confidence": 0.9,
  "rationale": "Brief 1-sentence reason for choosing this persona",
  "intent_type": "routine|skill_or_task|direct_action|media_share|chat",
  "matched_routine_id": null,
  "routine_action": null
}
''';

    final prompt = '''
USER REQUEST: "$query"

AVAILABLE PERSONAS:
${jsonEncode(personaCatalog)}

AVAILABLE AUTONOMOUS ROUTINES:
${jsonEncode(routineCatalog)}
''';

    final decoded = await _aiService.sendStructuredJsonRequest(
      systemPrompt: systemPrompt,
      prompt: prompt,
      minMaxTokens: 768,
      temperatureOverride: 0.15,
    );

    final pickedId = JsonHelpers.asOptionalText(decoded['persona_id']);
    final matchedRoutineId =
        JsonHelpers.asOptionalText(decoded['matched_routine_id']);
    final routineAction =
        JsonHelpers.asOptionalText(decoded['routine_action'])?.toLowerCase();
    final confidence =
        (JsonHelpers.asDouble(decoded['confidence']) ?? 0.75).clamp(0.0, 1.0);
    final rationale = JsonHelpers.asOptionalText(decoded['rationale']) ??
        'Matched based on task domain and available skills.';
    final intent = _parseIntentType(
      JsonHelpers.asOptionalText(decoded['intent_type']),
      query,
    );

    AutonomousRoutine? matchedRoutine;
    if (matchedRoutineId != null) {
      for (final r in routines) {
        if (r.id == matchedRoutineId) {
          matchedRoutine = r;
          break;
        }
      }
    }

    AgentPersona chosen = fallbackPersona;
    if (pickedId != null) {
      for (final p in livePersonas) {
        if (p.id == pickedId) {
          chosen = p;
          break;
        }
      }
    }
    if (matchedRoutine != null && intent == EcosystemIntentType.routine) {
      for (final p in livePersonas) {
        if (p.id == matchedRoutine.personaId) {
          chosen = p;
          break;
        }
      }
    }

    return PersonaRoutingDecision(
      persona: chosen,
      wasAutoSelected: true,
      confidence: confidence,
      rationale: rationale,
      intentType: intent,
      matchedRoutineId: matchedRoutine?.id,
      routineAction: matchedRoutine != null ? (routineAction ?? 'run') : null,
      effectiveQuery: query,
    );
  }

  PersonaRoutingDecision _heuristicFallback(
    String query, {
    required List<AgentPersona> livePersonas,
    required AgentPersona fallbackPersona,
    required List<CustomSkill> enabledSkills,
    required List<AutonomousRoutine> routines,
  }) {
    final lower = query.toLowerCase();
    final skillMap = {for (final s in enabledSkills) s.id: s};

    // Check routine match first
    if (lower.contains('routine') || lower.contains('macro')) {
      for (final r in routines) {
        if (lower.contains(r.name.toLowerCase()) ||
            lower.contains(r.id.toLowerCase())) {
          final routinePersona = livePersonas.firstWhere(
            (p) => p.id == r.personaId,
            orElse: () => fallbackPersona,
          );
          final action = lower.contains('disable') || lower.contains('pause')
              ? 'disable'
              : (lower.contains('enable') || lower.contains('resume')
                  ? 'enable'
                  : 'run');
          return PersonaRoutingDecision(
            persona: routinePersona,
            wasAutoSelected: true,
            confidence: 0.85,
            rationale: 'Matched routine "${r.name}"',
            intentType: EcosystemIntentType.routine,
            matchedRoutineId: r.id,
            routineAction: action,
            effectiveQuery: query,
          );
        }
      }
    }

    AgentPersona best = fallbackPersona;
    int bestScore = 0;

    for (final p in livePersonas) {
      int score = 0;
      final tokens = <String>{
        ..._tokenize(p.name),
        ..._tokenize(p.description),
        for (final sid in p.assignedSkillIds)
          if (skillMap.containsKey(sid)) ...[
            ..._tokenize(skillMap[sid]!.name),
            ...skillMap[sid]!
                .triggerKeywords
                .map((k) => k.trim().toLowerCase()),
          ],
      };

      for (final tok in tokens) {
        if (tok.length >= 3 && lower.contains(tok)) {
          score += 2;
        }
      }
      if (score > bestScore && p.id != fallbackPersona.id) {
        bestScore = score;
        best = p;
      }
    }

    return PersonaRoutingDecision(
      persona: best,
      wasAutoSelected: true,
      confidence: bestScore > 0 ? 0.7 : 0.5,
      rationale: bestScore > 0
          ? 'Matched "${best.name}" via skill and domain keywords'
          : 'Default fallback persona',
      intentType: _heuristicIntentType(query),
      effectiveQuery: query,
    );
  }

  static EcosystemIntentType _parseIntentType(String? raw, String query) {
    switch (raw?.trim().toLowerCase()) {
      case 'routine':
        return EcosystemIntentType.routine;
      case 'media_share':
        return EcosystemIntentType.mediaShare;
      case 'skill_or_task':
        return EcosystemIntentType.skillOrTask;
      case 'direct_action':
        return EcosystemIntentType.directAction;
      case 'chat':
        return EcosystemIntentType.chat;
      default:
        return _heuristicIntentType(query);
    }
  }

  static EcosystemIntentType _heuristicIntentType(String query) {
    final lower = query.toLowerCase();
    if (lower.contains('screenshot') ||
        lower.contains('take a photo') ||
        lower.contains('take photo') ||
        lower.contains('click a photo') ||
        lower.contains('selfie') ||
        lower.contains('record audio') ||
        lower.contains('send me the photo') ||
        lower.contains('send photo') ||
        lower.contains('send image') ||
        lower.contains('send video') ||
        lower.contains('send the video') ||
        lower.contains('send file') ||
        lower.contains('send document') ||
        lower.contains('latest photo') ||
        lower.contains('latest video')) {
      return EcosystemIntentType.mediaShare;
    }
    if (lower.contains('open ') ||
        lower.contains('whatsapp') ||
        lower.contains('send ') ||
        lower.contains('call ') ||
        lower.contains('alarm') ||
        lower.contains('youtube') ||
        lower.contains('wifi') ||
        lower.contains('wi-fi') ||
        lower.contains('bluetooth') ||
        lower.contains('brightness') ||
        lower.contains('volume') ||
        lower.contains('flashlight') ||
        lower.contains('torch') ||
        lower.contains('battery') ||
        lower.contains('location') ||
        lower.contains('notification') ||
        lower.contains('clipboard') ||
        lower.contains('file') ||
        lower.contains('read ') ||
        lower.contains('write ') ||
        lower.contains('check ')) {
      return EcosystemIntentType.skillOrTask;
    }
    return EcosystemIntentType.chat;
  }

  static bool _isTrivialGreeting(String input) {
    final clean = input.trim().toLowerCase().replaceAll(RegExp(r'[!?.]+$'), '');
    if (clean.isEmpty || clean.length > 18) return false;
    const greetings = {
      'hi',
      'hi there',
      'hello',
      'hello there',
      'hey',
      'hey there',
      'ok',
      'okay',
      'thanks',
      'thank you',
      'ty',
      'cool',
      'nice',
      'got it',
      'yes',
      'no',
      'bye',
      'good morning',
      'good evening',
      'good night',
    };
    return greetings.contains(clean);
  }

  static Iterable<String> _tokenize(String text) {
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 3);
  }
}
