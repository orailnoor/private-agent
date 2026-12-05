import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/agent_persona.dart';
import '../models/persona_memory.dart';
import '../utils/json_helpers.dart';
import 'ai_service.dart';

class PersonaMemoryService {
  static final PersonaMemoryService _instance =
      PersonaMemoryService._internal();
  factory PersonaMemoryService() => _instance;
  PersonaMemoryService._internal();

  final Map<String, PersonaMemoryState> _cache = {};
  final Map<String, DateTime> _loadedMtimes = {};
  final Map<String, Future<void>> _pendingQueues = {};

  bool _skipDiskIoForTest = false;
  Future<Directory> Function()? _directoryProvider;

  final ValueNotifier<int> memoryChangedNotifier = ValueNotifier(0);

  @visibleForTesting
  void configureForTest({
    Map<String, PersonaMemoryState>? initialMemories,
    Future<Directory> Function()? directoryProvider,
    bool skipDiskIo = false,
  }) {
    _cache.clear();
    _loadedMtimes.clear();
    _pendingQueues.clear();
    if (initialMemories != null) {
      initialMemories.forEach((id, state) {
        _cache[id] = state.copyWith(personaId: id);
      });
    }
    _directoryProvider = directoryProvider;
    _skipDiskIoForTest = skipDiskIo;
    memoryChangedNotifier.value++;
  }

  Future<Directory> get _memoryDirectory async {
    final baseDir = _directoryProvider != null
        ? await _directoryProvider!()
        : await getApplicationDocumentsDirectory();
    return Directory('${baseDir.path}/persona_memories');
  }

  String _safeFileStem(String personaId) {
    final cleaned = personaId.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'default_persona' : cleaned;
  }

  Future<File> _fileForPersona(String personaId) async {
    final dir = await _memoryDirectory;
    return File('${dir.path}/${_safeFileStem(personaId)}.json');
  }

  Future<T> _serialized<T>(String personaId, Future<T> Function() action) {
    final prev = _pendingQueues[personaId] ?? Future<void>.value();
    final completer = Completer<T>();
    _pendingQueues[personaId] = prev.then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<PersonaMemoryState> loadMemory(String personaId) async {
    if (_skipDiskIoForTest) {
      return _cache[personaId] ?? PersonaMemoryState(personaId: personaId);
    }
    try {
      final file = await _fileForPersona(personaId);
      if (!await file.exists()) {
        final empty = PersonaMemoryState(personaId: personaId);
        _cache[personaId] = empty;
        _loadedMtimes.remove(personaId);
        return empty;
      }

      final stat = await file.stat();
      final cached = _cache[personaId];
      final cachedMtime = _loadedMtimes[personaId];
      if (cached != null &&
          cachedMtime != null &&
          !stat.modified.isAfter(cachedMtime)) {
        return cached;
      }

      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        final empty = PersonaMemoryState(personaId: personaId);
        _cache[personaId] = empty;
        _loadedMtimes[personaId] = stat.modified;
        return empty;
      }

      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final parsed = PersonaMemoryState.fromJson(
          Map<String, dynamic>.from(decoded),
        ).copyWith(personaId: personaId);
        _cache[personaId] = parsed;
        _loadedMtimes[personaId] = stat.modified;
        return parsed;
      }
    } catch (e) {
      developer.log(
        'Error loading persona memory for $personaId: $e',
        name: 'PersonaMemoryService',
      );
    }
    return _cache[personaId] ?? PersonaMemoryState(personaId: personaId);
  }

  /// Returns the currently cached memory synchronously if loaded (used in UI badges).
  PersonaMemoryState? getCachedMemory(String personaId) => _cache[personaId];

  Future<void> _saveMemory(PersonaMemoryState state) async {
    final normalized = state.copyWith(updatedAt: DateTime.now());
    _cache[normalized.personaId] = normalized;

    if (!_skipDiskIoForTest) {
      try {
        final dir = await _memoryDirectory;
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final target = await _fileForPersona(normalized.personaId);
        final tmp = File('${target.path}.tmp');
        await tmp.writeAsString(jsonEncode(normalized.toJson()), flush: true);
        await tmp.rename(target.path);
        final stat = await target.stat();
        _loadedMtimes[normalized.personaId] = stat.modified;
      } catch (e) {
        developer.log(
          'Error saving persona memory for ${normalized.personaId}: $e',
          name: 'PersonaMemoryService',
        );
      }
    }
    memoryChangedNotifier.value++;
  }

  Future<void> deleteMemoryForPersona(String personaId) async {
    await _serialized(personaId, () async {
      _cache.remove(personaId);
      _loadedMtimes.remove(personaId);
      if (!_skipDiskIoForTest) {
        try {
          final file = await _fileForPersona(personaId);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (e) {
          developer.log(
            'Error deleting persona memory for $personaId: $e',
            name: 'PersonaMemoryService',
          );
        }
      }
      memoryChangedNotifier.value++;
    });
  }

  Future<void> clearMemory(String personaId) async {
    await _serialized(personaId, () async {
      await _saveMemory(PersonaMemoryState(personaId: personaId));
    });
  }

  Future<void> replaceMemory(PersonaMemoryState state) async {
    await _serialized(state.personaId, () async {
      await _saveMemory(state);
    });
  }

  Future<PersonaMemoryState> mergeMemory(
    String targetPersonaId,
    PersonaMemoryState incoming,
    PersonaMemoryConfig config,
  ) async {
    return _serialized(targetPersonaId, () async {
      final current = await loadMemory(targetPersonaId);
      final facts = List<PersonaCoreFact>.from(current.coreFacts);
      for (final f in incoming.coreFacts) {
        _upsertFactInList(
          facts,
          factText: f.fact,
          category: f.category,
          importance: f.importance,
          isPinned: f.isPinned,
          source: f.source,
        );
      }

      final profiles = List<PersonaEntityProfile>.from(current.entityProfiles);
      for (final p in incoming.entityProfiles) {
        _upsertEntityInList(
          profiles,
          name: p.name,
          aliases: p.aliases,
          channel: p.channel,
          preferences: p.preferences,
          summary: p.summary,
          isPinned: p.isPinned,
          lastInteractionAt: p.lastInteractionAt,
        );
      }

      final existingEpIds = current.episodes.map((e) => e.id).toSet();
      final existingEpSigs = current.episodes
          .map((e) => '${e.timestamp.toIso8601String()}::${e.summary.toLowerCase()}')
          .toSet();
      final episodes = List<PersonaEpisode>.from(current.episodes);
      for (final ep in incoming.episodes) {
        final sig =
            '${ep.timestamp.toIso8601String()}::${ep.summary.toLowerCase()}';
        if (!existingEpIds.contains(ep.id) && !existingEpSigs.contains(sig)) {
          episodes.add(ep);
        }
      }
      episodes.sort((a, b) => b.timestamp.compareTo(a.timestamp));

      final merged = _enforceGuardrails(
        current.copyWith(
          personaId: targetPersonaId,
          coreFacts: facts,
          entityProfiles: profiles,
          episodes: episodes,
        ),
        config,
      );
      await _saveMemory(merged);
      return merged;
    });
  }

  /// Builds a bounded, screen- and query-aware memory prompt block with zero LLM calls.
  Future<String> buildPromptContext(
    AgentPersona persona, {
    required String queryText,
    String? screenContent,
  }) async {
    if (!persona.memoryConfig.enabled) return '';
    final state = await loadMemory(persona.id);
    return buildPromptContextFromState(
      persona,
      state,
      queryText: queryText,
      screenContent: screenContent,
    );
  }

  /// Synchronous deterministic prompt context builder (also usable directly in tests).
  String buildPromptContextFromState(
    AgentPersona persona,
    PersonaMemoryState state, {
    required String queryText,
    String? screenContent,
  }) {
    final config = persona.memoryConfig;
    if (!config.enabled || state.isEmpty || config.maxPromptChars <= 0) {
      return '';
    }

    final budget = config.maxPromptChars;
    final queryLower = queryText.toLowerCase();
    final screenLower = (screenContent ?? '').toLowerCase();
    final combinedLower = '$queryLower\n$screenLower';
    final queryTokens = _tokenize(queryText);
    final screenTokens = _tokenize(screenContent ?? '');
    final combinedTokens = {...queryTokens, ...screenTokens};

    // 1. Select Tier 1 Core Facts (pinned first, then importance, then recency)
    final sortedFacts = List<PersonaCoreFact>.from(state.coreFacts)
      ..sort((a, b) {
        if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
        final impCmp = b.importance.compareTo(a.importance);
        if (impCmp != 0) return impCmp;
        return b.updatedAt.compareTo(a.updatedAt);
      });

    // 2. Score Tier 2 Contact/Entity Profiles against query + live screen dump
    final scoredProfiles = <_Scored<PersonaEntityProfile>>[];
    for (final profile in state.entityProfiles) {
      double score = 0;
      if (_matchesEntityInText(profile, queryLower)) score += 100;
      if (screenLower.isNotEmpty && _matchesEntityInText(profile, screenLower)) {
        score += 85;
      }
      final profileTokens = _tokenize('${profile.preferences} ${profile.summary}');
      score += _jaccard(combinedTokens, profileTokens) * 20;
      if (profile.isPinned) score += 18;
      final ageHours =
          DateTime.now().difference(profile.lastInteractionAt).inHours.abs();
      score += 12 / (1 + ageHours / 48.0);
      scoredProfiles.add(_Scored(profile, score));
    }
    scoredProfiles.sort((a, b) => b.score.compareTo(a.score));

    final selectedProfiles = <PersonaEntityProfile>[];
    for (final item in scoredProfiles) {
      if (selectedProfiles.length >= 5) break;
      final isRelevant = item.score >= 25 ||
          item.item.isPinned ||
          selectedProfiles.length < 2;
      if (isRelevant) {
        selectedProfiles.add(item.item);
      }
    }
    final selectedEntityNamesLower = selectedProfiles
        .expand((p) => [p.name, ...p.aliases])
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();

    // 3. Score Tier 3 Episodes by entity overlap, keyword similarity & recency
    final scoredEpisodes = <_Scored<PersonaEpisode>>[];
    for (final ep in state.episodes) {
      double score = 0;
      for (final ent in ep.entities) {
        final entLower = ent.trim().toLowerCase();
        if (entLower.length >= 2 &&
            (_containsWordOrPhrase(combinedLower, entLower) ||
                selectedEntityNamesLower.contains(entLower))) {
          score += 55;
        }
      }
      final epTokens =
          _tokenize('${ep.goalOrQuery} ${ep.summary} ${ep.replySnippet}');
      score += _jaccard(combinedTokens, epTokens) * 40;
      final ageHours =
          DateTime.now().difference(ep.timestamp).inHours.abs();
      score += 25 / (1 + ageHours / 24.0);
      if (ep.outcome == 'success') score += 4;
      scoredEpisodes.add(_Scored(ep, score));
    }
    scoredEpisodes.sort((a, b) => b.score.compareTo(a.score));
    final selectedEpisodes =
        scoredEpisodes.take(5).map((e) => e.item).toList();

    // 4. Format within strict budget
    final factLines = sortedFacts.map((f) {
      final tag = f.isPinned ? 'PIN' : f.category.toUpperCase();
      return '- [$tag] ${_truncate(f.fact, 200)}';
    }).toList();

    final profileLines = selectedProfiles.map((p) {
      final details = <String>[];
      if (p.preferences.isNotEmpty) {
        details.add('Prefs: ${_truncate(p.preferences, 120)}');
      }
      if (p.summary.isNotEmpty) {
        details.add(_truncate(p.summary, 160));
      }
      final ch = p.channel != 'general' ? ' (${p.channel})' : '';
      return '- ${p.name}$ch: ${details.isEmpty ? 'Known contact' : details.join(' | ')}';
    }).toList();

    final episodeLines = selectedEpisodes.map((ep) {
      final dateStr = _shortDate(ep.timestamp);
      final entitiesStr =
          ep.entities.isNotEmpty ? '[${ep.entities.take(3).join(', ')}] ' : '';
      final replyPart = ep.replySnippet.isNotEmpty
          ? ' | Reply: "${_truncate(ep.replySnippet, 90)}"'
          : '';
      return '- [$dateStr ${ep.source}] $entitiesStr${_truncate(ep.summary, 150)}$replyPart';
    }).toList();

    final hasProfiles = profileLines.isNotEmpty;
    final hasEpisodes = episodeLines.isNotEmpty;

    final int factBudget = !hasProfiles && !hasEpisodes
        ? budget
        : (budget * 0.45).round();
    final int profileBudget =
        !hasEpisodes ? (budget * 0.55).round() : (budget * 0.30).round();

    final out = StringBuffer();
    out.writeln('PERSONA MEMORY (${persona.name}):');

    void appendSection(String header, List<String> lines, int sectionCap) {
      if (lines.isEmpty) return;
      final remainingGlobal = budget - out.length;
      final cap = remainingGlobal < sectionCap ? remainingGlobal : sectionCap;
      if (cap <= header.length + 12) return;

      final sectionBuf = StringBuffer()..writeln(header);
      bool addedAny = false;
      for (final line in lines) {
        if (sectionBuf.length + line.length + 1 <= cap) {
          sectionBuf.writeln(line);
          addedAny = true;
        } else if (!addedAny) {
          final avail = cap - sectionBuf.length - 1;
          if (avail >= 24) {
            sectionBuf.writeln(_truncate(line, avail));
            addedAny = true;
          }
          break;
        } else {
          break;
        }
      }
      if (addedAny) {
        out.write(sectionBuf.toString());
      }
    }

    appendSection('Core Facts & Rules:', factLines, factBudget);
    appendSection('Relevant Contact / Entity Profiles:', profileLines, profileBudget);
    appendSection(
      'Recent Relevant Interactions:',
      episodeLines,
      budget - out.length,
    );

    final rendered = out.toString().trim();
    if (rendered == 'PERSONA MEMORY (${persona.name}):') return '';
    return rendered.length > budget
        ? rendered.substring(0, budget).trimRight()
        : rendered;
  }

  /// Selectively captures and learns from an execution using buffered observations.
  Future<void> recordExecution({
    required AgentPersona persona,
    required AiService aiService,
    required String source,
    required String goalOrQuery,
    required String outcome,
    String? finalReply,
    List<Map<String, dynamic>> observations = const [],
    bool triggerAutoCondense = true,
  }) async {
    if (!persona.memoryConfig.enabled) return;
    if (_shouldSkipExecution(
      source: source,
      goalOrQuery: goalOrQuery,
      outcome: outcome,
      finalReply: finalReply,
      observations: observations,
    )) {
      return;
    }

    final currentSnapshot = await loadMemory(persona.id);

    Map<String, dynamic>? extracted;
    if (aiService.isConfigured) {
      try {
        extracted = await _runReflectionLlm(
          persona: persona,
          currentState: currentSnapshot,
          aiService: aiService,
          source: source,
          goalOrQuery: goalOrQuery,
          outcome: outcome,
          finalReply: finalReply,
          observations: observations,
        );
      } catch (e) {
        developer.log(
          'Persona memory reflection fallback ($source): $e',
          name: 'PersonaMemoryService',
        );
      }
    }

    final updatedState = await _serialized(persona.id, () async {
      final latest = await loadMemory(persona.id);
      final facts = List<PersonaCoreFact>.from(latest.coreFacts);
      final profiles = List<PersonaEntityProfile>.from(latest.entityProfiles);
      final episodes = List<PersonaEpisode>.from(latest.episodes);

      if (extracted != null) {
        final shouldRemember =
            JsonHelpers.asBool(extracted['should_remember'], fallback: true);
        if (!shouldRemember) {
          return latest;
        }
        _applyReflectionPayload(
          extracted: extracted,
          source: source,
          goalOrQuery: goalOrQuery,
          outcome: outcome,
          finalReply: finalReply,
          facts: facts,
          profiles: profiles,
          episodes: episodes,
        );
      } else {
        _appendDeterministicEpisode(
          source: source,
          goalOrQuery: goalOrQuery,
          outcome: outcome,
          finalReply: finalReply,
          observations: observations,
          episodes: episodes,
        );
      }

      episodes.sort((a, b) => b.timestamp.compareTo(a.timestamp));

      final nextState = _enforceGuardrails(
        latest.copyWith(
          coreFacts: facts,
          entityProfiles: profiles,
          episodes: episodes,
          totalExecutionsRecorded: latest.totalExecutionsRecorded + 1,
        ),
        persona.memoryConfig,
      );
      await _saveMemory(nextState);
      return nextState;
    });

    if (triggerAutoCondense &&
        updatedState.uncondensedEpisodeCount >=
            persona.memoryConfig.condenseThreshold) {
      await condenseMemory(
        persona: persona,
        aiService: aiService,
        force: false,
      );
    }
  }

  /// Consolidates uncondensed episodes into Core Facts & Contact Profiles.
  Future<MemoryCondensationResult> condenseMemory({
    required AgentPersona persona,
    required AiService aiService,
    bool force = false,
  }) async {
    final config = persona.memoryConfig;
    final initial = await loadMemory(persona.id);
    final factsBefore = initial.coreFacts.length;
    final profilesBefore = initial.entityProfiles.length;
    final episodesBefore = initial.episodes.length;

    final uncondensed = initial.episodes.where((e) => !e.isCondensed).toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    final keepRecentTail = force ? 0 : (config.maxEpisodes ~/ 5).clamp(2, 5);
    final batchToCondense = uncondensed.length > keepRecentTail
        ? uncondensed.sublist(0, uncondensed.length - keepRecentTail)
        : (force ? uncondensed : const <PersonaEpisode>[]);

    if (batchToCondense.isEmpty &&
        initial.coreFacts.length <= config.maxCoreFacts &&
        initial.entityProfiles.length <= config.maxEntityProfiles &&
        initial.episodes.length <= config.maxEpisodes) {
      return MemoryCondensationResult(
        episodesCondensed: 0,
        factsBefore: factsBefore,
        factsAfter: factsBefore,
        profilesBefore: profilesBefore,
        profilesAfter: profilesBefore,
        episodesBefore: episodesBefore,
        episodesAfter: episodesBefore,
        usedLlm: false,
        summary: 'Memory is already within thresholds; nothing to condense.',
      );
    }

    Map<String, dynamic>? llmConsolidated;
    bool usedLlm = false;
    if (aiService.isConfigured &&
        (batchToCondense.isNotEmpty ||
            initial.coreFacts.length > config.maxCoreFacts)) {
      try {
        llmConsolidated = await _runCondensationLlm(
          persona: persona,
          state: initial,
          batchToCondense: batchToCondense,
          aiService: aiService,
        );
        usedLlm = true;
      } catch (e) {
        developer.log(
          'Condensation LLM fallback for ${persona.id}: $e',
          name: 'PersonaMemoryService',
        );
      }
    }

    final finalState = await _serialized(persona.id, () async {
      final latest = await loadMemory(persona.id);
      var facts = List<PersonaCoreFact>.from(latest.coreFacts);
      var profiles = List<PersonaEntityProfile>.from(latest.entityProfiles);
      final condensedIds = batchToCondense.map((e) => e.id).toSet();

      if (llmConsolidated != null) {
        final pinnedFacts = facts.where((f) => f.isPinned).toList();
        final rawFacts = llmConsolidated['consolidated_core_facts'];
        if (rawFacts is List) {
          final mergedFacts = <PersonaCoreFact>[...pinnedFacts];
          for (final item in rawFacts.whereType<Map>()) {
            final map = Map<String, dynamic>.from(item);
            final text = JsonHelpers.asOptionalText(map['fact']);
            if (text == null) continue;
            _upsertFactInList(
              mergedFacts,
              factText: text,
              category: JsonHelpers.asOptionalText(map['category']) ?? 'pattern',
              importance: JsonHelpers.asInt(map['importance'], fallback: 3),
              isPinned: false,
              source: 'condensed',
            );
          }
          facts = mergedFacts;
        }

        final rawProfiles = llmConsolidated['entity_updates'];
        if (rawProfiles is List) {
          for (final item in rawProfiles.whereType<Map>()) {
            final map = Map<String, dynamic>.from(item);
            final name = JsonHelpers.asOptionalText(map['name']);
            if (name == null) continue;
            _upsertEntityInList(
              profiles,
              name: name,
              aliases: JsonHelpers.asStringList(map['aliases']),
              channel: JsonHelpers.asOptionalText(map['channel']) ?? 'general',
              preferences: JsonHelpers.asString(map['preferences']) ?? '',
              summary: JsonHelpers.asString(map['summary']) ?? '',
              incrementCount: false,
            );
          }
        }
      }

      final episodes = latest.episodes.map((ep) {
        if (condensedIds.contains(ep.id)) {
          return ep.copyWith(isCondensed: true);
        }
        return ep;
      }).toList()
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));

      final compacted = _enforceGuardrails(
        latest.copyWith(
          coreFacts: facts,
          entityProfiles: profiles,
          episodes: episodes,
          lastCondensedAt: DateTime.now(),
        ),
        config,
      );
      await _saveMemory(compacted);
      return compacted;
    });

    final modeLabel = usedLlm ? 'LLM consolidated' : 'Deterministic pruned';
    return MemoryCondensationResult(
      episodesCondensed: batchToCondense.length,
      factsBefore: factsBefore,
      factsAfter: finalState.coreFacts.length,
      profilesBefore: profilesBefore,
      profilesAfter: finalState.entityProfiles.length,
      episodesBefore: episodesBefore,
      episodesAfter: finalState.episodes.length,
      usedLlm: usedLlm,
      summary:
          '$modeLabel ${batchToCondense.length} episode(s). Facts: $factsBefore→${finalState.coreFacts.length}, Contacts: $profilesBefore→${finalState.entityProfiles.length}, Episodes: $episodesBefore→${finalState.episodes.length}.',
    );
  }

  // --- Manual CRUD operations for Memory Inspector UI ---

  Future<PersonaMemoryState> upsertCoreFact(
    String personaId,
    PersonaCoreFact fact,
    PersonaMemoryConfig config,
  ) async {
    return _serialized(personaId, () async {
      final latest = await loadMemory(personaId);
      final list = List<PersonaCoreFact>.from(latest.coreFacts);
      final idx = list.indexWhere((f) => f.id == fact.id);
      if (idx >= 0) {
        list[idx] = fact.copyWith(updatedAt: DateTime.now());
      } else {
        list.insert(0, fact);
      }
      final updated =
          _enforceGuardrails(latest.copyWith(coreFacts: list), config);
      await _saveMemory(updated);
      return updated;
    });
  }

  Future<PersonaMemoryState> deleteCoreFact(
    String personaId,
    String factId,
  ) async {
    return _serialized(personaId, () async {
      final latest = await loadMemory(personaId);
      final list = latest.coreFacts.where((f) => f.id != factId).toList();
      final updated = latest.copyWith(coreFacts: list);
      await _saveMemory(updated);
      return updated;
    });
  }

  Future<PersonaMemoryState> upsertEntityProfile(
    String personaId,
    PersonaEntityProfile profile,
    PersonaMemoryConfig config,
  ) async {
    return _serialized(personaId, () async {
      final latest = await loadMemory(personaId);
      final list = List<PersonaEntityProfile>.from(latest.entityProfiles);
      final idx = list.indexWhere((p) => p.id == profile.id);
      if (idx >= 0) {
        list[idx] = profile;
      } else {
        list.insert(0, profile);
      }
      final updated =
          _enforceGuardrails(latest.copyWith(entityProfiles: list), config);
      await _saveMemory(updated);
      return updated;
    });
  }

  Future<PersonaMemoryState> deleteEntityProfile(
    String personaId,
    String profileId,
  ) async {
    return _serialized(personaId, () async {
      final latest = await loadMemory(personaId);
      final list =
          latest.entityProfiles.where((p) => p.id != profileId).toList();
      final updated = latest.copyWith(entityProfiles: list);
      await _saveMemory(updated);
      return updated;
    });
  }

  Future<PersonaMemoryState> deleteEpisode(
    String personaId,
    String episodeId,
  ) async {
    return _serialized(personaId, () async {
      final latest = await loadMemory(personaId);
      final list = latest.episodes.where((e) => e.id != episodeId).toList();
      final updated = latest.copyWith(episodes: list);
      await _saveMemory(updated);
      return updated;
    });
  }

  // --- Internal Reflection, Condensation & Guardrail Helpers ---

  bool _shouldSkipExecution({
    required String source,
    required String goalOrQuery,
    required String outcome,
    String? finalReply,
    required List<Map<String, dynamic>> observations,
  }) {
    final cleanQuery = goalOrQuery.trim().toLowerCase();
    final cleanReply = (finalReply ?? '').trim().toLowerCase();

    if (outcome == 'cancelled' && observations.isEmpty) {
      return true;
    }

    if ((source == 'chat' || source == 'telegram') && observations.isEmpty) {
      if (cleanQuery.length < 3) return true;
      const trivialTokens = {
        'hi',
        'hello',
        'hey',
        'ok',
        'okay',
        'thanks',
        'thank you',
        'ty',
        'cool',
        'got it',
        'yes',
        'no',
        'bye',
        'good morning',
        'good night',
        'great',
      };
      const memoryCues = [
        'remember',
        'prefer',
        'always',
        'never',
        'my ',
        'name is',
        'rate',
        'price',
        'quote',
        'client',
        'contact',
        'rule',
        '@',
      ];
      final hasCue = memoryCues.any(cleanQuery.contains);
      if (!hasCue &&
          (trivialTokens.contains(cleanQuery) || cleanQuery.length <= 10)) {
        return true;
      }
    }

    if (source == 'routine') {
      final hadReplyAction = observations.any((o) {
        final action = o['action']?.toString() ?? '';
        return action == 'type_text' || action == 'send_sms';
      });
      if (!hadReplyAction &&
          (cleanReply.contains('no unread') ||
              cleanReply.contains('no new message') ||
              cleanReply.contains('nothing to reply') ||
              cleanReply.contains('already replied'))) {
        return true;
      }
    }

    return false;
  }

  Future<Map<String, dynamic>> _runReflectionLlm({
    required AgentPersona persona,
    required PersonaMemoryState currentState,
    required AiService aiService,
    required String source,
    required String goalOrQuery,
    required String outcome,
    String? finalReply,
    required List<Map<String, dynamic>> observations,
  }) {
    const systemPrompt = '''
You are a concise Persona Memory Extractor. Given an execution trace, extract ONLY durable, genuinely useful facts, contact/entity profiles, and a short episode summary so the persona stays stateful on future runs.

Rules:
- Avoid storing trivial UI navigation steps ("clicked back", "scrolled down") as facts.
- Capture WHO was interacted with (contacts, businesses, handles), WHAT they asked/needed, HOW the persona responded, and any tone/preference/rule learned.
- Reuse existing entity names and update or replace outdated facts instead of duplicating.
- If nothing meaningful happened (e.g., pure no-op), set "should_remember": false.

Respond with ONLY a JSON object:
{
  "should_remember": true,
  "episode": {
    "summary": "1-2 sentence summary of the interaction/task and result",
    "entities": ["Contact or Entity Name"],
    "reply_snippet": "Key reply sent or answer given (<= 140 chars, empty if none)"
  },
  "entity_updates": [
    {
      "name": "Contact Name",
      "aliases": [],
      "channel": "whatsapp|telegram|email|sms|general",
      "preferences": "Interaction style or preference if observed",
      "summary": "Updated context/relationship/topic note"
    }
  ],
  "fact_updates": [
    {
      "fact": "Concise durable rule, preference, or pattern",
      "category": "rule|preference|fact|pattern",
      "importance": 3,
      "replaces_fact_text": null
    }
  ]
}
''';

    final existingFactsDigest = currentState.coreFacts
        .take(15)
        .map((f) => '- ${f.fact}')
        .join('\n');
    final existingProfilesDigest = currentState.entityProfiles
        .take(20)
        .map((p) => '- ${p.name} (${p.channel}): ${p.summary}')
        .join('\n');

    final obsPayload = observations.take(20).toList();
    final prompt = '''
PERSONA: ${persona.name} — ${persona.description}
EXECUTION SOURCE: $source | OUTCOME: $outcome
GOAL / USER QUERY: ${_truncate(goalOrQuery, 500)}
FINAL REPLY / RESULT: ${_truncate(finalReply ?? '', 500)}

STEP OBSERVATIONS:
${jsonEncode(obsPayload)}

EXISTING CORE FACTS (avoid duplicating):
${existingFactsDigest.isEmpty ? '(None)' : existingFactsDigest}

EXISTING CONTACT / ENTITY PROFILES (update by matching name):
${existingProfilesDigest.isEmpty ? '(None)' : existingProfilesDigest}
''';

    return aiService.sendStructuredJsonRequest(
      systemPrompt: systemPrompt,
      prompt: prompt,
      minMaxTokens: 1500,
      temperatureOverride: 0.2,
    );
  }

  Future<Map<String, dynamic>> _runCondensationLlm({
    required AgentPersona persona,
    required PersonaMemoryState state,
    required List<PersonaEpisode> batchToCondense,
    required AiService aiService,
  }) {
    const systemPrompt = '''
You are a Persona Memory Consolidator. Merge older episodic logs and existing non-pinned core facts into a compact, non-redundant set of durable facts and updated contact profiles.

Rules:
- Keep within max_core_facts.
- Newer episodes supersede older conflicting facts.
- Do NOT repeat pinned facts provided in the prompt; only return consolidated non-pinned core facts and entity profile updates.

Respond with ONLY a JSON object:
{
  "consolidated_core_facts": [
    {"fact": "Concise durable insight/rule", "category": "rule|preference|fact|pattern", "importance": 3}
  ],
  "entity_updates": [
    {"name": "Contact Name", "aliases": [], "channel": "whatsapp|telegram|email|sms|general", "preferences": "...", "summary": "..."}
  ]
}
''';

    final pinnedFacts =
        state.coreFacts.where((f) => f.isPinned).map((f) => f.fact).toList();
    final nonPinnedFacts =
        state.coreFacts.where((f) => !f.isPinned).map((f) => f.fact).toList();
    final remainingFactSlots =
        (persona.memoryConfig.maxCoreFacts - pinnedFacts.length).clamp(1, 50);

    final prompt = '''
PERSONA: ${persona.name}
MAX NON-PINNED CORE FACTS TARGET: $remainingFactSlots

PINNED FACTS (preserved automatically — do not duplicate):
${jsonEncode(pinnedFacts)}

EXISTING NON-PINNED FACTS:
${jsonEncode(nonPinnedFacts)}

EXISTING CONTACT PROFILES:
${jsonEncode(state.entityProfiles.take(30).map((p) => p.toJson()).toList())}

EPISODES TO CONDENSE (oldest first):
${jsonEncode(batchToCondense.map((e) => e.toJson()).toList())}
''';

    return aiService.sendStructuredJsonRequest(
      systemPrompt: systemPrompt,
      prompt: prompt,
      minMaxTokens: 2048,
      temperatureOverride: 0.2,
    );
  }

  void _applyReflectionPayload({
    required Map<String, dynamic> extracted,
    required String source,
    required String goalOrQuery,
    required String outcome,
    String? finalReply,
    required List<PersonaCoreFact> facts,
    required List<PersonaEntityProfile> profiles,
    required List<PersonaEpisode> episodes,
  }) {
    final now = DateTime.now();
    final epRaw = extracted['episode'];
    final epMap = epRaw is Map ? Map<String, dynamic>.from(epRaw) : const {};
    final summary = JsonHelpers.asOptionalText(epMap['summary']) ??
        _truncate(goalOrQuery, 140);
    final entities = JsonHelpers.asStringList(epMap['entities']);
    final replySnippet = JsonHelpers.asString(epMap['reply_snippet'])?.trim() ??
        _truncate(finalReply ?? '', 140);

    episodes.insert(
      0,
      PersonaEpisode(
        id: 'ep_${now.microsecondsSinceEpoch}',
        timestamp: now,
        source: source,
        goalOrQuery: _truncate(goalOrQuery, 200),
        entities: entities,
        summary: _truncate(summary, 280),
        replySnippet: _truncate(replySnippet, 160),
        outcome: outcome,
      ),
    );

    final entityUpdates = extracted['entity_updates'];
    if (entityUpdates is List) {
      for (final item in entityUpdates.whereType<Map>()) {
        final map = Map<String, dynamic>.from(item);
        final name = JsonHelpers.asOptionalText(map['name']);
        if (name == null) continue;
        _upsertEntityInList(
          profiles,
          name: name,
          aliases: JsonHelpers.asStringList(map['aliases']),
          channel: JsonHelpers.asOptionalText(map['channel']) ?? 'general',
          preferences: JsonHelpers.asString(map['preferences'])?.trim() ?? '',
          summary: JsonHelpers.asString(map['summary'])?.trim() ?? '',
          lastInteractionAt: now,
        );
      }
    }

    final factUpdates = extracted['fact_updates'];
    if (factUpdates is List) {
      for (final item in factUpdates.whereType<Map>()) {
        final map = Map<String, dynamic>.from(item);
        final factText = JsonHelpers.asOptionalText(map['fact']);
        if (factText == null) continue;
        final replaces =
            JsonHelpers.asOptionalText(map['replaces_fact_text']);
        _upsertFactInList(
          facts,
          factText: factText,
          category: JsonHelpers.asOptionalText(map['category']) ?? 'fact',
          importance: JsonHelpers.asInt(map['importance'], fallback: 3),
          replacesFactText: replaces,
          source: 'learned',
        );
      }
    }
  }

  void _appendDeterministicEpisode({
    required String source,
    required String goalOrQuery,
    required String outcome,
    String? finalReply,
    required List<Map<String, dynamic>> observations,
    required List<PersonaEpisode> episodes,
  }) {
    final now = DateTime.now();
    final typedReplies = observations
        .where((o) => o['action'] == 'type_text')
        .map((o) => (o['params'] is Map ? o['params']['text'] : null)?.toString() ?? '')
        .where((s) => s.trim().isNotEmpty)
        .toList();
    final replySnippet = typedReplies.isNotEmpty
        ? typedReplies.join(' / ')
        : (finalReply ?? '');

    episodes.insert(
      0,
      PersonaEpisode(
        id: 'ep_${now.microsecondsSinceEpoch}',
        timestamp: now,
        source: source,
        goalOrQuery: _truncate(goalOrQuery, 200),
        summary: _truncate(
          '$goalOrQuery (${observations.length} step(s), $outcome)',
          240,
        ),
        replySnippet: _truncate(replySnippet, 140),
        outcome: outcome,
      ),
    );
  }

  void _upsertFactInList(
    List<PersonaCoreFact> facts, {
    required String factText,
    String category = 'fact',
    int importance = 3,
    bool isPinned = false,
    String? replacesFactText,
    String source = 'learned',
  }) {
    final now = DateTime.now();
    final normNew = factText.trim().toLowerCase();

    if (replacesFactText != null && replacesFactText.trim().isNotEmpty) {
      final normTarget = replacesFactText.trim().toLowerCase();
      final repIdx = facts.indexWhere(
        (f) => !f.isPinned && f.fact.trim().toLowerCase() == normTarget,
      );
      if (repIdx >= 0) {
        facts[repIdx] = facts[repIdx].copyWith(
          fact: factText.trim(),
          category: category,
          importance: importance.clamp(1, 5),
          source: source,
          updatedAt: now,
        );
        return;
      }
    }

    final dupIdx = facts.indexWhere(
      (f) => f.fact.trim().toLowerCase() == normNew,
    );
    if (dupIdx >= 0) {
      final existing = facts[dupIdx];
      facts[dupIdx] = existing.copyWith(
        importance: importance > existing.importance
            ? importance.clamp(1, 5)
            : existing.importance,
        isPinned: existing.isPinned || isPinned,
        updatedAt: now,
      );
      return;
    }

    facts.insert(
      0,
      PersonaCoreFact(
        id: 'fact_${now.microsecondsSinceEpoch}_${facts.length}',
        fact: factText.trim(),
        category: category,
        isPinned: isPinned,
        importance: importance.clamp(1, 5),
        source: source,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  void _upsertEntityInList(
    List<PersonaEntityProfile> profiles, {
    required String name,
    List<String> aliases = const [],
    String channel = 'general',
    String preferences = '',
    String summary = '',
    bool isPinned = false,
    bool incrementCount = true,
    DateTime? lastInteractionAt,
  }) {
    final now = lastInteractionAt ?? DateTime.now();
    final normName = name.trim().toLowerCase();
    final normAliases =
        aliases.map((a) => a.trim().toLowerCase()).where((a) => a.isNotEmpty).toSet();

    final idx = profiles.indexWhere((p) {
      if (p.name.trim().toLowerCase() == normName) return true;
      for (final a in p.aliases) {
        final al = a.trim().toLowerCase();
        if (al == normName || normAliases.contains(al)) return true;
      }
      return normAliases.contains(p.name.trim().toLowerCase());
    });

    if (idx >= 0) {
      final existing = profiles[idx];
      final mergedAliases = {
        ...existing.aliases,
        ...aliases,
      }.where((a) => a.trim().isNotEmpty && a.trim().toLowerCase() != existing.name.trim().toLowerCase()).toList();

      profiles[idx] = existing.copyWith(
        aliases: mergedAliases,
        channel: channel != 'general' ? channel : existing.channel,
        preferences:
            preferences.trim().isNotEmpty ? preferences.trim() : existing.preferences,
        summary: summary.trim().isNotEmpty ? summary.trim() : existing.summary,
        isPinned: existing.isPinned || isPinned,
        interactionCount: incrementCount
            ? existing.interactionCount + 1
            : existing.interactionCount,
        lastInteractionAt: now,
      );
      return;
    }

    profiles.insert(
      0,
      PersonaEntityProfile(
        id: 'ent_${now.microsecondsSinceEpoch}_${profiles.length}',
        name: name.trim(),
        aliases: aliases,
        channel: channel,
        preferences: preferences.trim(),
        summary: summary.trim(),
        isPinned: isPinned,
        interactionCount: 1,
        lastInteractionAt: now,
      ),
    );
  }

  PersonaMemoryState _enforceGuardrails(
    PersonaMemoryState state,
    PersonaMemoryConfig config,
  ) {
    // 1. Core facts cap (preserve pinned first, then importance, then recency)
    var facts = List<PersonaCoreFact>.from(state.coreFacts);
    if (facts.length > config.maxCoreFacts) {
      final pinned = facts.where((f) => f.isPinned).toList();
      final unpinned = facts.where((f) => !f.isPinned).toList()
        ..sort((a, b) {
          final imp = b.importance.compareTo(a.importance);
          return imp != 0 ? imp : b.updatedAt.compareTo(a.updatedAt);
        });
      final unpinnedSlots =
          (config.maxCoreFacts - pinned.length).clamp(0, config.maxCoreFacts);
      facts = [...pinned, ...unpinned.take(unpinnedSlots)];
    }

    // 2. Contact / Entity profiles cap (preserve pinned, then most recent)
    var profiles = List<PersonaEntityProfile>.from(state.entityProfiles);
    if (profiles.length > config.maxEntityProfiles) {
      final pinned = profiles.where((p) => p.isPinned).toList();
      final unpinned = profiles.where((p) => !p.isPinned).toList()
        ..sort((a, b) => b.lastInteractionAt.compareTo(a.lastInteractionAt));
      final unpinnedSlots = (config.maxEntityProfiles - pinned.length)
          .clamp(0, config.maxEntityProfiles);
      profiles = [...pinned, ...unpinned.take(unpinnedSlots)];
    }

    // 3. Episodic log cap (newest first; trim oldest condensed first if over cap)
    var episodes = List<PersonaEpisode>.from(state.episodes)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    if (episodes.length > config.maxEpisodes) {
      episodes = episodes.take(config.maxEpisodes).toList();
    }

    return state.copyWith(
      coreFacts: facts,
      entityProfiles: profiles,
      episodes: episodes,
    );
  }

  bool _matchesEntityInText(PersonaEntityProfile profile, String haystackLower) {
    if (_containsWordOrPhrase(haystackLower, profile.name.trim().toLowerCase())) {
      return true;
    }
    for (final alias in profile.aliases) {
      if (_containsWordOrPhrase(haystackLower, alias.trim().toLowerCase())) {
        return true;
      }
    }
    return false;
  }

  bool _containsWordOrPhrase(String haystackLower, String needleLower) {
    if (needleLower.length < 2 || haystackLower.isEmpty) return false;
    final escaped = RegExp.escape(needleLower);
    final pattern = RegExp('(?:^|[^a-z0-9])$escaped(?:\$|[^a-z0-9])');
    return pattern.hasMatch(haystackLower);
  }

  Set<String> _tokenize(String text) {
    const stopWords = {
      'the',
      'and',
      'for',
      'with',
      'that',
      'this',
      'from',
      'your',
      'have',
      'what',
      'when',
      'where',
      'how',
      'who',
      'are',
      'was',
      'were',
      'will',
      'can',
      'not',
      'but',
      'you',
      'into',
      'about',
    };
    return text
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 2 && !stopWords.contains(w))
        .toSet();
  }

  double _jaccard(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0.0;
    final inter = a.intersection(b).length;
    if (inter == 0) return 0.0;
    final union = a.union(b).length;
    return inter / union;
  }

  String _truncate(String text, int maxLen) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.length <= maxLen) return clean;
    return '${clean.substring(0, maxLen - 1).trimRight()}…';
  }

  String _shortDate(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d';
  }
}

class _Scored<T> {
  final T item;
  final double score;
  const _Scored(this.item, this.score);
}
