import 'dart:convert';
import 'dart:developer' as developer;
import '../models/custom_skill.dart';
import 'ai_service.dart';
import 'custom_skill_service.dart';
import 'persona_service.dart';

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
  }) async {
    if (availableSkills.isEmpty) {
      return null;
    }

    // Prioritize user-created skills before built-in system templates
    final orderedSkills = [
      ...availableSkills.where((s) => !s.isSystemTemplate),
      ...availableSkills.where((s) => s.isSystemTemplate),
    ];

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

    final prompt = '''
USER REQUEST: "$userGoal"

AVAILABLE SKILLS CATALOG:
${jsonEncode(skillsSchema)}

Which skill should handle this, and what are the extracted parameters?
''';

    try {
      final parsed = await _aiService.sendStructuredJsonRequest(
        systemPrompt: systemPrompt,
        prompt: prompt,
        minMaxTokens: 1024,
        temperatureOverride: temperatureOverride ?? 0.2,
      );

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

          developer.log(
            'Skill Matched: ${matchedSkill.name} with params $extracted',
            name: 'SkillRouter',
          );
          return SkillMatchResult(
            skill: matchedSkill,
            extractedParameters: extracted,
            confidence: confidence,
            matchSource: 'llm',
          );
        }
      }
    } catch (e) {
      developer.log('Skill routing LLM error: $e', name: 'SkillRouter');
    }

    if (keywordCandidate != null &&
        keywordCandidate.parameters.every((p) => !p.isRequired)) {
      final defaults = <String, String>{};
      for (final p in keywordCandidate.parameters) {
        if (p.defaultValue != null) {
          defaults[p.name] = p.defaultValue!;
        }
      }
      return SkillMatchResult(
        skill: keywordCandidate,
        extractedParameters: defaults,
        confidence: 0.75,
        matchSource: 'keyword_fallback',
      );
    }

    return null;
  }
}
