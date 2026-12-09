import 'dart:convert';
import 'dart:developer' as developer;
import '../models/custom_skill.dart';
import 'ai_service.dart';
import 'custom_skill_service.dart';
import 'persona_service.dart';

class SkillRoutingDiagnostic {
  final List<String> offeredSkillIds;
  final List<String> offeredSkillNames;
  final String? matchedSkillId;
  final String? matchedSkillName;
  final double confidence;
  final String matchSource;
  final Map<String, String> extractedParameters;
  final String? rejectionReason;
  final String? catalogSummary;
  final Map<String, dynamic>? rawRouterResponse;
  final int? llmDurationMs;

  const SkillRoutingDiagnostic({
    required this.offeredSkillIds,
    required this.offeredSkillNames,
    this.matchedSkillId,
    this.matchedSkillName,
    this.confidence = 0.0,
    this.matchSource = 'none',
    this.extractedParameters = const {},
    this.rejectionReason,
    this.catalogSummary,
    this.rawRouterResponse,
    this.llmDurationMs,
  });

  Map<String, dynamic> toDebugMap() => {
        'offered_skill_ids': offeredSkillIds,
        'offered_skills': offeredSkillNames,
        if (matchedSkillId != null) 'matched_skill_id': matchedSkillId,
        if (matchedSkillName != null) 'matched_skill_name': matchedSkillName,
        'confidence': confidence,
        'match_source': matchSource,
        if (extractedParameters.isNotEmpty)
          'extracted_parameters': extractedParameters,
        if (rejectionReason != null) 'rejection_reason': rejectionReason,
        if (rawRouterResponse != null) 'raw_router_response': rawRouterResponse,
        if (catalogSummary != null) 'catalog': catalogSummary,
        if (llmDurationMs != null) 'llm_duration_ms': llmDurationMs,
      };
}

class SkillMatchResult {
  final CustomSkill skill;
  final Map<String, String> extractedParameters;
  final double confidence;
  final String matchSource; // 'llm' | 'keyword_fallback' | 'direct_sandbox'

  SkillMatchResult({
    required this.skill,
    required this.extractedParameters,
    this.confidence = 1.0,
    this.matchSource = 'llm',
  });

  /// Substitute parameter placeholders in a recipe string (e.g. "{recipient}" -> "Alice")
  String applyParameters(String text) {
    String result = text;
    extractedParameters.forEach((key, value) {
      result = result.replaceAll('{$key}', value);
    });
    return result;
  }
}

class SkillRouterService {
  final AiService _aiService;
  final CustomSkillService _skillService = CustomSkillService();
  final PersonaService _personaService = PersonaService();

  SkillRouterService(this._aiService);

  /// Analyzes user request against non-draft skills assigned to the active persona.
  Future<SkillMatchResult?> routeTask(String userGoal) async {
    final activePersona = _personaService.getActivePersona();
    final availableSkills = _skillService.getSkillsByIds(
      activePersona.assignedSkillIds,
      includeDisabled: false,
      includeDrafts: false,
    );

    return routeTaskWithSkills(
      userGoal,
      availableSkills,
      temperatureOverride: activePersona.temperatureOverride,
    );
  }

  /// Evaluates [userGoal] against an explicit [availableSkills] list.
  /// Used both for live routing and isolated Dry-Run / Sandbox simulations.
  Future<SkillMatchResult?> routeTaskWithSkills(
    String userGoal,
    List<CustomSkill> availableSkills, {
    double? temperatureOverride,
    void Function(SkillRoutingDiagnostic diagnostic)? onDiagnostic,
  }) async {
    if (availableSkills.isEmpty) {
      onDiagnostic?.call(
        const SkillRoutingDiagnostic(
          offeredSkillIds: [],
          offeredSkillNames: [],
          rejectionReason: 'No enabled non-draft skills assigned to persona.',
        ),
      );
      return null;
    }

    // Prioritize user-created skills before built-in system templates
    final orderedSkills = [
      ...availableSkills.where((s) => !s.isSystemTemplate),
      ...availableSkills.where((s) => s.isSystemTemplate),
    ];
    final offeredIds = orderedSkills.map((s) => s.id).toList();
    final offeredNames = orderedSkills.map((s) => s.name).toList();

    // Fast-path keyword check for deterministic fallback if LLM fails
    final lowerGoal = userGoal.toLowerCase();
    CustomSkill? keywordCandidate;
    for (final skill in orderedSkills) {
      for (final kw in skill.triggerKeywords) {
        if (kw.trim().isNotEmpty && lowerGoal.contains(kw.toLowerCase())) {
          keywordCandidate = skill;
          break;
        }
      }
      if (keywordCandidate != null) break;
    }

    final skillsSchema = orderedSkills
        .map((s) => {
              'id': s.id,
              'name': s.name,
              'description': s.description,
              'is_custom': !s.isSystemTemplate,
              'trigger_keywords': s.triggerKeywords,
              'parameters': s.parameters
                  .map((p) => {
                        'name': p.name,
                        'description': p.description,
                        'type': p.type,
                        'is_required': p.isRequired,
                        if (p.defaultValue != null)
                          'default_value': p.defaultValue,
                      })
                  .toList(),
            })
        .toList();

    const systemPrompt = '''
You are a precise task intent router. Analyze the user request against the available skills catalog.
If the user request can be accomplished by one of the skills, return a JSON object with the matched skill ID and extracted parameters.
Only match a skill if ALL of its is_required parameters can be extracted cleanly from the request (or have a default_value) and the skill matches the whole task intent (do not force a single-target send skill onto open-ended monitoring or checking requests without concrete target values).
If both a user-created custom skill (is_custom: true) and a built-in system template fit the request, prefer the custom skill.
If no skill matches, return {"matched_skill_id": null}.

RESPONSE FORMAT (JSON ONLY, NO MARKDOWN):
{
  "matched_skill_id": "skill_id_or_null",
  "confidence": 0.95,
  "parameters": {
    "param_name": "extracted_value"
  }
}
''';

    final encodedCatalog = jsonEncode(skillsSchema);
    final prompt = '''
USER REQUEST: "$userGoal"

AVAILABLE SKILLS CATALOG:
$encodedCatalog

Which skill should handle this, and what are the extracted parameters?
''';

    Map<String, dynamic>? parsed;
    String? routerRejection;
    final routerStopwatch = Stopwatch()..start();

    try {
      parsed = await _aiService.sendStructuredJsonRequest(
        systemPrompt: systemPrompt,
        prompt: prompt,
        minMaxTokens: 1024,
        temperatureOverride: temperatureOverride ?? 0.2,
      );
      routerStopwatch.stop();

      final matchedId = parsed['matched_skill_id'] is bool
          ? null
          : parsed['matched_skill_id']?.toString();
      final confidence = parsed['confidence'] is num
          ? (parsed['confidence'] as num).toDouble()
          : (double.tryParse(parsed['confidence']?.toString() ?? '') ?? 0.0);

      if (matchedId != null && matchedId != 'null' && confidence >= 0.7) {
        CustomSkill? matchedSkill;
        for (final s in availableSkills) {
          if (s.id == matchedId) {
            matchedSkill = s;
            break;
          }
        }
        if (matchedSkill != null) {
          final rawParams = parsed['parameters'] is Map
              ? Map<String, dynamic>.from(parsed['parameters'] as Map)
              : const <String, dynamic>{};
          final Map<String, String> extracted = {};
          rawParams.forEach((k, v) {
            if (v != null) {
              extracted[k] = v.toString();
            }
          });

          for (final p in matchedSkill.parameters) {
            if (!extracted.containsKey(p.name) || extracted[p.name]!.isEmpty) {
              if (p.defaultValue != null) {
                extracted[p.name] = p.defaultValue!;
              }
            }
          }

          final invalidRequired = matchedSkill.parameters
              .where(
                (p) =>
                    p.isRequired &&
                    _isMissingOrPlaceholderValue(
                      p,
                      extracted[p.name],
                      userGoal,
                    ),
              )
              .map((p) => p.name)
              .toList();

          if (invalidRequired.isNotEmpty) {
            routerRejection =
                'Rejected "${matchedSkill.name}": missing or placeholder required parameter(s) ${invalidRequired.join(', ')}.';
            developer.log(routerRejection, name: 'SkillRouter');
          } else {
            developer.log(
              'Skill Matched: ${matchedSkill.name} with params $extracted',
              name: 'SkillRouter',
            );
            onDiagnostic?.call(
              SkillRoutingDiagnostic(
                offeredSkillIds: offeredIds,
                offeredSkillNames: offeredNames,
                matchedSkillId: matchedSkill.id,
                matchedSkillName: matchedSkill.name,
                confidence: confidence,
                matchSource: 'llm',
                extractedParameters: extracted,
                catalogSummary: encodedCatalog,
                rawRouterResponse: parsed,
                llmDurationMs: routerStopwatch.elapsedMilliseconds,
              ),
            );
            return SkillMatchResult(
              skill: matchedSkill,
              extractedParameters: extracted,
              confidence: confidence,
              matchSource: 'llm',
            );
          }
        } else {
          routerRejection = 'Router returned unknown skill ID "$matchedId".';
        }
      } else {
        routerRejection = matchedId == null || matchedId == 'null'
            ? 'Router returned matched_skill_id: null (confidence=${confidence.toStringAsFixed(2)}).'
            : 'Router confidence ${confidence.toStringAsFixed(2)} below 0.70 threshold for "$matchedId".';
      }
    } catch (e) {
      routerStopwatch.stop();
      routerRejection = 'Skill routing LLM error: $e';
      developer.log(routerRejection, name: 'SkillRouter');
    }

    final elapsedMs = routerStopwatch.elapsedMilliseconds;

    if (keywordCandidate != null &&
        keywordCandidate.parameters.every((p) => !p.isRequired)) {
      final defaults = <String, String>{};
      for (final p in keywordCandidate.parameters) {
        if (p.defaultValue != null) {
          defaults[p.name] = p.defaultValue!;
        }
      }
      onDiagnostic?.call(
        SkillRoutingDiagnostic(
          offeredSkillIds: offeredIds,
          offeredSkillNames: offeredNames,
          matchedSkillId: keywordCandidate.id,
          matchedSkillName: keywordCandidate.name,
          confidence: 0.75,
          matchSource: 'keyword_fallback',
          extractedParameters: defaults,
          rejectionReason: routerRejection,
          catalogSummary: encodedCatalog,
          rawRouterResponse: parsed,
          llmDurationMs: elapsedMs,
        ),
      );
      return SkillMatchResult(
        skill: keywordCandidate,
        extractedParameters: defaults,
        confidence: 0.75,
        matchSource: 'keyword_fallback',
      );
    }

    onDiagnostic?.call(
      SkillRoutingDiagnostic(
        offeredSkillIds: offeredIds,
        offeredSkillNames: offeredNames,
        rejectionReason:
            routerRejection ?? 'No skill matched and no keyword fallback applied.',
        catalogSummary: encodedCatalog,
        rawRouterResponse: parsed,
        llmDurationMs: elapsedMs,
      ),
    );
    return null;
  }

  static bool _isMissingOrPlaceholderValue(
    SkillParameter param,
    String? rawValue,
    String userGoal,
  ) {
    if (rawValue == null) return true;
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty) return true;

    final lower = trimmed.toLowerCase();
    final lowerParam = param.name.toLowerCase();
    if (lower == '{$lowerParam}' ||
        (lower.startsWith('{') && lower.endsWith('}')) ||
        (lower.startsWith('<') && lower.endsWith('>'))) {
      return true;
    }

    const genericPlaceholders = {
      'n/a',
      'na',
      'none',
      'null',
      'unknown',
      'tbd',
      'dynamic',
      'varies',
      'placeholder',
    };
    if (genericPlaceholders.contains(lower)) return true;

    final isTargetRecipientParam = lowerParam.contains('recipient') ||
        lowerParam.contains('contact') ||
        lowerParam.contains('person') ||
        lowerParam.contains('user') ||
        lowerParam == 'to';
    if (isTargetRecipientParam) {
      const targetPlaceholders = {
        'unread',
        'unread chat',
        'unread chats',
        'unread message',
        'unread messages',
        'contact',
        'contacts',
        'anyone',
        'everyone',
        'someone',
        'sender',
        'recipient',
        'chat',
        'chats',
        'people',
      };
      if (targetPlaceholders.contains(lower)) return true;
    }

    final lowerGoal = userGoal.toLowerCase();
    final isOpenEndedScan = lowerGoal.contains('unread') ||
        lowerGoal.contains('each chat') ||
        lowerGoal.contains('each unread') ||
        lowerGoal.contains('look for chats') ||
        lowerGoal.contains('auto-respond') ||
        lowerGoal.contains('auto responder') ||
        lowerGoal.contains('auto reply');
    final isMessageParam = lowerParam.contains('message') ||
        lowerParam.contains('reply') ||
        lowerParam.contains('body') ||
        lowerParam == 'text';
    if (isOpenEndedScan && isMessageParam) {
      const messagePlaceholders = {
        'polite reply',
        'a polite reply',
        'polite response',
        'appropriate reply',
        'contextual reply',
        'reply',
        'response',
        'message',
      };
      if (messagePlaceholders.contains(lower)) return true;
    }

    return false;
  }
}
