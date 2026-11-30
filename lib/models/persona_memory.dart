import '../utils/json_helpers.dart';

class PersonaCoreFact {
  final String id;
  final String fact;
  final String category; // 'rule' | 'preference' | 'fact' | 'pattern'
  final bool isPinned;
  final int importance; // 1..5
  final String source; // 'learned' | 'condensed' | 'manual' | 'imported'
  final DateTime createdAt;
  final DateTime updatedAt;

  PersonaCoreFact({
    required this.id,
    required this.fact,
    this.category = 'fact',
    this.isPinned = false,
    this.importance = 3,
    this.source = 'learned',
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'fact': fact,
        'category': category,
        'is_pinned': isPinned,
        'importance': importance,
        'source': source,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };

  factory PersonaCoreFact.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final createdStr = JsonHelpers.asOptionalText(json['created_at']);
    final updatedStr = JsonHelpers.asOptionalText(json['updated_at']);
    return PersonaCoreFact(
      id: JsonHelpers.asOptionalText(json['id']) ??
          'fact_${now.microsecondsSinceEpoch}',
      fact: JsonHelpers.asString(json['fact'])?.trim() ?? '',
      category: _normalizeCategory(JsonHelpers.asOptionalText(json['category'])),
      isPinned: JsonHelpers.asBool(json['is_pinned'], fallback: false),
      importance: JsonHelpers.asInt(json['importance'], fallback: 3).clamp(1, 5),
      source: JsonHelpers.asOptionalText(json['source']) ?? 'learned',
      createdAt:
          createdStr != null ? (DateTime.tryParse(createdStr) ?? now) : now,
      updatedAt:
          updatedStr != null ? (DateTime.tryParse(updatedStr) ?? now) : now,
    );
  }

  static String _normalizeCategory(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'rule':
      case 'preference':
      case 'pattern':
      case 'fact':
        return raw!.trim().toLowerCase();
      default:
        return 'fact';
    }
  }

  PersonaCoreFact copyWith({
    String? id,
    String? fact,
    String? category,
    bool? isPinned,
    int? importance,
    String? source,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return PersonaCoreFact(
      id: id ?? this.id,
      fact: fact ?? this.fact,
      category: category ?? this.category,
      isPinned: isPinned ?? this.isPinned,
      importance: importance ?? this.importance,
      source: source ?? this.source,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class PersonaEntityProfile {
  final String id;
  final String name;
  final List<String> aliases;
  final String channel; // 'whatsapp' | 'telegram' | 'email' | 'sms' | 'general'
  final String preferences;
  final String summary;
  final bool isPinned;
  final int interactionCount;
  final DateTime lastInteractionAt;

  PersonaEntityProfile({
    required this.id,
    required this.name,
    this.aliases = const [],
    this.channel = 'general',
    this.preferences = '',
    this.summary = '',
    this.isPinned = false,
    this.interactionCount = 1,
    DateTime? lastInteractionAt,
  }) : lastInteractionAt = lastInteractionAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'aliases': aliases,
        'channel': channel,
        'preferences': preferences,
        'summary': summary,
        'is_pinned': isPinned,
        'interaction_count': interactionCount,
        'last_interaction_at': lastInteractionAt.toIso8601String(),
      };

  factory PersonaEntityProfile.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final lastStr = JsonHelpers.asOptionalText(json['last_interaction_at']);
    return PersonaEntityProfile(
      id: JsonHelpers.asOptionalText(json['id']) ??
          'entity_${now.microsecondsSinceEpoch}',
      name: JsonHelpers.asOptionalText(json['name']) ?? 'Contact',
      aliases: JsonHelpers.asStringList(json['aliases']),
      channel: JsonHelpers.asOptionalText(json['channel'])?.toLowerCase() ??
          'general',
      preferences: JsonHelpers.asString(json['preferences'])?.trim() ?? '',
      summary: JsonHelpers.asString(json['summary'])?.trim() ?? '',
      isPinned: JsonHelpers.asBool(json['is_pinned'], fallback: false),
      interactionCount:
          JsonHelpers.asInt(json['interaction_count'], fallback: 1).clamp(1, 99999),
      lastInteractionAt:
          lastStr != null ? (DateTime.tryParse(lastStr) ?? now) : now,
    );
  }

  PersonaEntityProfile copyWith({
    String? id,
    String? name,
    List<String>? aliases,
    String? channel,
    String? preferences,
    String? summary,
    bool? isPinned,
    int? interactionCount,
    DateTime? lastInteractionAt,
  }) {
    return PersonaEntityProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      aliases: aliases ?? this.aliases,
      channel: channel ?? this.channel,
      preferences: preferences ?? this.preferences,
      summary: summary ?? this.summary,
      isPinned: isPinned ?? this.isPinned,
      interactionCount: interactionCount ?? this.interactionCount,
      lastInteractionAt: lastInteractionAt ?? this.lastInteractionAt,
    );
  }
}

class PersonaEpisode {
  final String id;
  final DateTime timestamp;
  final String source; // 'routine' | 'task' | 'chat' | 'telegram'
  final String goalOrQuery;
  final List<String> entities;
  final String summary;
  final String replySnippet;
  final String outcome; // 'success' | 'failed' | 'cancelled' | 'info'
  final bool isCondensed;

  PersonaEpisode({
    required this.id,
    DateTime? timestamp,
    this.source = 'task',
    required this.goalOrQuery,
    this.entities = const [],
    required this.summary,
    this.replySnippet = '',
    this.outcome = 'success',
    this.isCondensed = false,
  }) : timestamp = timestamp ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'source': source,
        'goal_or_query': goalOrQuery,
        'entities': entities,
        'summary': summary,
        'reply_snippet': replySnippet,
        'outcome': outcome,
        'is_condensed': isCondensed,
      };

  factory PersonaEpisode.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final tsStr = JsonHelpers.asOptionalText(json['timestamp']);
    return PersonaEpisode(
      id: JsonHelpers.asOptionalText(json['id']) ??
          'ep_${now.microsecondsSinceEpoch}',
      timestamp: tsStr != null ? (DateTime.tryParse(tsStr) ?? now) : now,
      source: JsonHelpers.asOptionalText(json['source'])?.toLowerCase() ?? 'task',
      goalOrQuery: JsonHelpers.asString(json['goal_or_query'])?.trim() ?? '',
      entities: JsonHelpers.asStringList(json['entities']),
      summary: JsonHelpers.asString(json['summary'])?.trim() ?? '',
      replySnippet: JsonHelpers.asString(json['reply_snippet'])?.trim() ?? '',
      outcome:
          JsonHelpers.asOptionalText(json['outcome'])?.toLowerCase() ?? 'success',
      isCondensed: JsonHelpers.asBool(json['is_condensed'], fallback: false),
    );
  }

  PersonaEpisode copyWith({
    String? id,
    DateTime? timestamp,
    String? source,
    String? goalOrQuery,
    List<String>? entities,
    String? summary,
    String? replySnippet,
    String? outcome,
    bool? isCondensed,
  }) {
    return PersonaEpisode(
      id: id ?? this.id,
      timestamp: timestamp ?? this.timestamp,
      source: source ?? this.source,
      goalOrQuery: goalOrQuery ?? this.goalOrQuery,
      entities: entities ?? this.entities,
      summary: summary ?? this.summary,
      replySnippet: replySnippet ?? this.replySnippet,
      outcome: outcome ?? this.outcome,
      isCondensed: isCondensed ?? this.isCondensed,
    );
  }
}

class PersonaMemoryState {
  final String personaId;
  final List<PersonaCoreFact> coreFacts;
  final List<PersonaEntityProfile> entityProfiles;
  final List<PersonaEpisode> episodes;
  final DateTime? lastCondensedAt;
  final int totalExecutionsRecorded;
  final DateTime updatedAt;

  PersonaMemoryState({
    required this.personaId,
    this.coreFacts = const [],
    this.entityProfiles = const [],
    this.episodes = const [],
    this.lastCondensedAt,
    this.totalExecutionsRecorded = 0,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  bool get isEmpty =>
      coreFacts.isEmpty && entityProfiles.isEmpty && episodes.isEmpty;

  int get uncondensedEpisodeCount =>
      episodes.where((e) => !e.isCondensed).length;

  String get summaryCountsLabel =>
      '${coreFacts.length} facts • ${entityProfiles.length} contacts • ${episodes.length} episodes';

  Map<String, dynamic> toJson() => {
        'persona_id': personaId,
        'core_facts': coreFacts.map((f) => f.toJson()).toList(),
        'entity_profiles': entityProfiles.map((p) => p.toJson()).toList(),
        'episodes': episodes.map((e) => e.toJson()).toList(),
        if (lastCondensedAt != null)
          'last_condensed_at': lastCondensedAt!.toIso8601String(),
        'total_executions_recorded': totalExecutionsRecorded,
        'updated_at': updatedAt.toIso8601String(),
      };

  factory PersonaMemoryState.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final rawFacts = json['core_facts'];
    final rawProfiles = json['entity_profiles'];
    final rawEpisodes = json['episodes'];
    final lastCondStr = JsonHelpers.asOptionalText(json['last_condensed_at']);
    final updatedStr = JsonHelpers.asOptionalText(json['updated_at']);

    return PersonaMemoryState(
      personaId: JsonHelpers.asOptionalText(json['persona_id']) ?? '',
      coreFacts: rawFacts is List
          ? rawFacts
              .whereType<Map>()
              .map((m) =>
                  PersonaCoreFact.fromJson(Map<String, dynamic>.from(m)))
              .where((f) => f.fact.isNotEmpty)
              .toList()
          : const [],
      entityProfiles: rawProfiles is List
          ? rawProfiles
              .whereType<Map>()
              .map((m) =>
                  PersonaEntityProfile.fromJson(Map<String, dynamic>.from(m)))
              .where((p) => p.name.isNotEmpty)
              .toList()
          : const [],
      episodes: rawEpisodes is List
          ? rawEpisodes
              .whereType<Map>()
              .map((m) =>
                  PersonaEpisode.fromJson(Map<String, dynamic>.from(m)))
              .where((e) => e.summary.isNotEmpty || e.goalOrQuery.isNotEmpty)
              .toList()
          : const [],
      lastCondensedAt:
          lastCondStr != null ? DateTime.tryParse(lastCondStr) : null,
      totalExecutionsRecorded: JsonHelpers.asInt(
        json['total_executions_recorded'],
        fallback: 0,
      ).clamp(0, 1000000),
      updatedAt:
          updatedStr != null ? (DateTime.tryParse(updatedStr) ?? now) : now,
    );
  }

  PersonaMemoryState copyWith({
    String? personaId,
    List<PersonaCoreFact>? coreFacts,
    List<PersonaEntityProfile>? entityProfiles,
    List<PersonaEpisode>? episodes,
    DateTime? lastCondensedAt,
    bool clearLastCondensedAt = false,
    int? totalExecutionsRecorded,
    DateTime? updatedAt,
  }) {
    return PersonaMemoryState(
      personaId: personaId ?? this.personaId,
      coreFacts: coreFacts ?? this.coreFacts,
      entityProfiles: entityProfiles ?? this.entityProfiles,
      episodes: episodes ?? this.episodes,
      lastCondensedAt: clearLastCondensedAt
          ? null
          : (lastCondensedAt ?? this.lastCondensedAt),
      totalExecutionsRecorded:
          totalExecutionsRecorded ?? this.totalExecutionsRecorded,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class MemoryCondensationResult {
  final int episodesCondensed;
  final int factsBefore;
  final int factsAfter;
  final int profilesBefore;
  final int profilesAfter;
  final int episodesBefore;
  final int episodesAfter;
  final bool usedLlm;
  final String summary;

  const MemoryCondensationResult({
    required this.episodesCondensed,
    required this.factsBefore,
    required this.factsAfter,
    required this.profilesBefore,
    required this.profilesAfter,
    required this.episodesBefore,
    required this.episodesAfter,
    required this.usedLlm,
    required this.summary,
  });
}
