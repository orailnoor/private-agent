import 'package:flutter/material.dart';
import '../models/agent_persona.dart';
import '../models/persona_memory.dart';
import '../services/ai_service.dart';
import '../services/persona_memory_service.dart';

class PersonaMemoryScreen extends StatefulWidget {
  final AgentPersona persona;
  final AiService? aiService;

  const PersonaMemoryScreen({
    super.key,
    required this.persona,
    this.aiService,
  });

  @override
  State<PersonaMemoryScreen> createState() => _PersonaMemoryScreenState();
}

class _PersonaMemoryScreenState extends State<PersonaMemoryScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final PersonaMemoryService _memoryService = PersonaMemoryService();
  late final AiService _aiService;
  final TextEditingController _searchCtrl = TextEditingController();

  PersonaMemoryState? _state;
  bool _isLoading = true;
  bool _isCondensing = false;

  @override
  void initState() {
    super.initState();
    _aiService = widget.aiService ?? AiService();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(_onTabChanged);
    _memoryService.memoryChangedNotifier.addListener(_onExternalChange);
    _loadMemory();
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  void _onExternalChange() {
    if (mounted) _loadMemory();
  }

  Future<void> _loadMemory() async {
    if (!_aiService.isConfigured) {
      await _aiService.init();
    }
    final state = await _memoryService.loadMemory(widget.persona.id);
    if (!mounted) return;
    setState(() {
      _state = state;
      _isLoading = false;
    });
  }

  @override
  void dispose() {
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _memoryService.memoryChangedNotifier.removeListener(_onExternalChange);
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _condenseNow() async {
    setState(() => _isCondensing = true);
    try {
      final result = await _memoryService.condenseMemory(
        persona: widget.persona,
        aiService: _aiService,
        force: true,
      );
      await _loadMemory();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(result.summary)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Condensation failed: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    } finally {
      if (mounted) setState(() => _isCondensing = false);
    }
  }

  Future<void> _confirmClearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Persona Memory?'),
        content: Text(
          'This will permanently delete all learned facts, contact profiles, and episodic logs for "${widget.persona.name}".',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear All', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _memoryService.clearMemory(widget.persona.id);
      await _loadMemory();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Persona memory cleared.')),
      );
    }
  }

  Future<void> _showFactDialog([PersonaCoreFact? existing]) async {
    final textCtrl = TextEditingController(text: existing?.fact ?? '');
    String category = existing?.category ?? 'fact';
    int importance = existing?.importance ?? 3;
    bool isPinned = existing?.isPinned ?? true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'Add Core Fact / Rule' : 'Edit Core Fact'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: textCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Fact or Behavioral Rule *',
                    hintText: 'e.g. Hourly consulting rate is \$120; max 10% discount.',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Category',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: ['fact', 'rule', 'preference', 'pattern']
                      .map((cat) => ChoiceChip(
                            label: Text(cat, style: const TextStyle(fontSize: 11.5)),
                            selected: category == cat,
                            onSelected: (sel) {
                              if (sel) setDialogState(() => category = cat);
                            },
                          ))
                      .toList(),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Importance',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                    ),
                    Text(
                      '$importance / 5',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                Slider(
                  value: importance.toDouble(),
                  min: 1,
                  max: 5,
                  divisions: 4,
                  onChanged: (v) =>
                      setDialogState(() => importance = v.round()),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Pin Fact (Protect from condensation/pruning)',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  value: isPinned,
                  onChanged: (v) => setDialogState(() => isPinned = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (textCtrl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    final factText = textCtrl.text.trim();
    textCtrl.dispose();
    if (saved != true || factText.isEmpty) return;

    final now = DateTime.now();
    final updatedFact = existing != null
        ? existing.copyWith(
            fact: factText,
            category: category,
            importance: importance,
            isPinned: isPinned,
            updatedAt: now,
          )
        : PersonaCoreFact(
            id: 'fact_${now.microsecondsSinceEpoch}',
            fact: factText,
            category: category,
            importance: importance,
            isPinned: isPinned,
            source: 'manual',
            createdAt: now,
            updatedAt: now,
          );

    await _memoryService.upsertCoreFact(
      widget.persona.id,
      updatedFact,
      widget.persona.memoryConfig,
    );
    await _loadMemory();
  }

  Future<void> _showEntityDialog([PersonaEntityProfile? existing]) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final aliasesCtrl =
        TextEditingController(text: existing?.aliases.join(', ') ?? '');
    final prefsCtrl = TextEditingController(text: existing?.preferences ?? '');
    final summaryCtrl = TextEditingController(text: existing?.summary ?? '');
    String channel = existing?.channel ?? 'whatsapp';
    bool isPinned = existing?.isPinned ?? false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(
            existing == null ? 'Add Contact / Entity' : 'Edit Contact Profile',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Contact / Entity Name *',
                    hintText: 'e.g. Alice Johnson',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: aliasesCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Aliases / Phone / Handle (comma-separated)',
                    hintText: 'e.g. Alice, +15551234',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Channel',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: ['whatsapp', 'telegram', 'email', 'sms', 'general']
                      .map((ch) => ChoiceChip(
                            label: Text(ch, style: const TextStyle(fontSize: 11.5)),
                            selected: channel == ch,
                            onSelected: (sel) {
                              if (sel) setDialogState(() => channel = ch);
                            },
                          ))
                      .toList(),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: prefsCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Interaction Preferences',
                    hintText: 'e.g. Prefers concise bullet quotes, formal tone',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: summaryCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Relationship / Context Summary',
                    hintText: 'e.g. VIP client; quoted \$350 for logo design',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Pin Profile (Protect from LRU pruning)',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  value: isPinned,
                  onChanged: (v) => setDialogState(() => isPinned = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (nameCtrl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    final name = nameCtrl.text.trim();
    final aliases = aliasesCtrl.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final prefs = prefsCtrl.text.trim();
    final summary = summaryCtrl.text.trim();
    nameCtrl.dispose();
    aliasesCtrl.dispose();
    prefsCtrl.dispose();
    summaryCtrl.dispose();

    if (saved != true || name.isEmpty) return;

    final now = DateTime.now();
    final updatedProfile = existing != null
        ? existing.copyWith(
            name: name,
            aliases: aliases,
            channel: channel,
            preferences: prefs,
            summary: summary,
            isPinned: isPinned,
          )
        : PersonaEntityProfile(
            id: 'ent_${now.microsecondsSinceEpoch}',
            name: name,
            aliases: aliases,
            channel: channel,
            preferences: prefs,
            summary: summary,
            isPinned: isPinned,
            interactionCount: 1,
            lastInteractionAt: now,
          );

    await _memoryService.upsertEntityProfile(
      widget.persona.id,
      updatedProfile,
      widget.persona.memoryConfig,
    );
    await _loadMemory();
  }

  String _formatDate(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cfg = widget.persona.memoryConfig;
    final state = _state ?? PersonaMemoryState(personaId: widget.persona.id);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${widget.persona.name} Memory',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
            ),
            Text(
              cfg.enabled
                  ? 'Active • Budget ${cfg.maxPromptChars} chars'
                  : 'Memory Disabled on this Persona',
              style: const TextStyle(fontSize: 11.5, color: Colors.grey),
            ),
          ],
        ),
        bottom: TabBar(
          controller: _tabController,
          tabs: [
            Tab(
              icon: const Icon(Icons.lightbulb_outline_rounded, size: 18),
              text: 'Facts (${state.coreFacts.length})',
            ),
            Tab(
              icon: const Icon(Icons.people_outline_rounded, size: 18),
              text: 'Contacts (${state.entityProfiles.length})',
            ),
            Tab(
              icon: const Icon(Icons.history_rounded, size: 18),
              text: 'Episodes (${state.episodes.length})',
            ),
          ],
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _buildSummaryHeader(theme, state, cfg),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      hintText: 'Search facts, contacts, or episodes...',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildFactsTab(state),
                      _buildContactsTab(state),
                      _buildEpisodesTab(state),
                    ],
                  ),
                ),
              ],
            ),
      floatingActionButton: _tabController.index == 2
          ? null
          : FloatingActionButton.extended(
              onPressed: _tabController.index == 0
                  ? () => _showFactDialog()
                  : () => _showEntityDialog(),
              icon: const Icon(Icons.add_rounded),
              label: Text(
                _tabController.index == 0 ? 'Add Core Fact' : 'Add Contact',
              ),
            ),
    );
  }

  Widget _buildSummaryHeader(
    ThemeData theme,
    PersonaMemoryState state,
    PersonaMemoryConfig cfg,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        border: Border(
          bottom: BorderSide(color: Colors.grey.withValues(alpha: 0.16)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _statChip(
                'Facts ${state.coreFacts.length}/${cfg.maxCoreFacts}',
                theme.colorScheme.primary,
              ),
              _statChip(
                'Contacts ${state.entityProfiles.length}/${cfg.maxEntityProfiles}',
                Colors.teal,
              ),
              _statChip(
                'Episodes ${state.episodes.length}/${cfg.maxEpisodes}',
                Colors.indigo,
              ),
              _statChip(
                '${state.uncondensedEpisodeCount} uncondensed (triggers at ${cfg.condenseThreshold})',
                Colors.amber.shade800,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: (_isCondensing || state.isEmpty) ? null : _condenseNow,
                  icon: _isCondensing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.compress_rounded, size: 16),
                  label: Text(
                    _isCondensing ? 'Condensing...' : 'Condense Now',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: state.isEmpty ? null : _confirmClearAll,
                icon: const Icon(
                  Icons.delete_sweep_rounded,
                  size: 16,
                  color: Colors.redAccent,
                ),
                label: const Text(
                  'Clear',
                  style: TextStyle(fontSize: 12, color: Colors.redAccent),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _buildFactsTab(PersonaMemoryState state) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = state.coreFacts.where((f) {
      if (query.isEmpty) return true;
      return f.fact.toLowerCase().contains(query) ||
          f.category.toLowerCase().contains(query);
    }).toList();

    if (filtered.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No core facts yet. Facts are learned automatically from tasks, routines, and chats — or tap "Add Core Fact" to seed rules manually.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey),
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final fact = filtered[index];
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Chip(
                      label: Text(
                        fact.category.toUpperCase(),
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '★ ${fact.importance}/5 • ${fact.source}',
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: fact.isPinned ? 'Unpin' : 'Pin fact',
                      icon: Icon(
                        fact.isPinned
                            ? Icons.push_pin_rounded
                            : Icons.push_pin_outlined,
                        size: 18,
                        color: fact.isPinned
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey,
                      ),
                      onPressed: () async {
                        await _memoryService.upsertCoreFact(
                          widget.persona.id,
                          fact.copyWith(isPinned: !fact.isPinned),
                          widget.persona.memoryConfig,
                        );
                        await _loadMemory();
                      },
                    ),
                    IconButton(
                      tooltip: 'Edit fact',
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      onPressed: () => _showFactDialog(fact),
                    ),
                    IconButton(
                      tooltip: 'Delete fact',
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: Colors.redAccent,
                      ),
                      onPressed: () async {
                        await _memoryService.deleteCoreFact(
                          widget.persona.id,
                          fact.id,
                        );
                        await _loadMemory();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(fact.fact, style: const TextStyle(fontSize: 13.5)),
                const SizedBox(height: 4),
                Text(
                  'Updated ${_formatDate(fact.updatedAt)}',
                  style: const TextStyle(fontSize: 10.5, color: Colors.grey),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildContactsTab(PersonaMemoryState state) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = state.entityProfiles.where((p) {
      if (query.isEmpty) return true;
      return p.name.toLowerCase().contains(query) ||
          p.aliases.any((a) => a.toLowerCase().contains(query)) ||
          p.preferences.toLowerCase().contains(query) ||
          p.summary.toLowerCase().contains(query);
    }).toList();

    if (filtered.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No contact or entity profiles yet. Interactions with people/clients will automatically build profiles here, or tap "Add Contact" to pre-seed one.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey),
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final profile = filtered[index];
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 16,
                      child: Text(
                        profile.name.isNotEmpty
                            ? profile.name[0].toUpperCase()
                            : '?',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            profile.name,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14.5,
                            ),
                          ),
                          Text(
                            '${profile.channel} • ${profile.interactionCount} interaction(s) • ${_formatDate(profile.lastInteractionAt)}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.grey,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: profile.isPinned ? 'Unpin' : 'Pin contact',
                      icon: Icon(
                        profile.isPinned
                            ? Icons.push_pin_rounded
                            : Icons.push_pin_outlined,
                        size: 18,
                        color: profile.isPinned
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey,
                      ),
                      onPressed: () async {
                        await _memoryService.upsertEntityProfile(
                          widget.persona.id,
                          profile.copyWith(isPinned: !profile.isPinned),
                          widget.persona.memoryConfig,
                        );
                        await _loadMemory();
                      },
                    ),
                    IconButton(
                      tooltip: 'Edit contact',
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      onPressed: () => _showEntityDialog(profile),
                    ),
                    IconButton(
                      tooltip: 'Delete contact',
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: Colors.redAccent,
                      ),
                      onPressed: () async {
                        await _memoryService.deleteEntityProfile(
                          widget.persona.id,
                          profile.id,
                        );
                        await _loadMemory();
                      },
                    ),
                  ],
                ),
                if (profile.aliases.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Aliases: ${profile.aliases.join(', ')}',
                    style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                ],
                if (profile.preferences.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Preferences: ${profile.preferences}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                if (profile.summary.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    profile.summary,
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildEpisodesTab(PersonaMemoryState state) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = state.episodes.where((e) {
      if (query.isEmpty) return true;
      return e.summary.toLowerCase().contains(query) ||
          e.goalOrQuery.toLowerCase().contains(query) ||
          e.replySnippet.toLowerCase().contains(query) ||
          e.entities.any((ent) => ent.toLowerCase().contains(query));
    }).toList();

    if (filtered.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No execution episodes recorded yet. Completed routines, tasks, and chats will appear here.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey),
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final ep = filtered[index];
        final outcomeColor = ep.outcome == 'success'
            ? Colors.green
            : (ep.outcome == 'failed' ? Colors.redAccent : Colors.blue);

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Chip(
                      label: Text(
                        ep.source.toUpperCase(),
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: outcomeColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        ep.outcome.toUpperCase(),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: outcomeColor,
                        ),
                      ),
                    ),
                    if (ep.isCondensed) ...[
                      const SizedBox(width: 6),
                      const Chip(
                        label: Text(
                          'CONDENSED',
                          style: TextStyle(fontSize: 9.5),
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                    const Spacer(),
                    IconButton(
                      tooltip: 'Delete episode',
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: Colors.redAccent,
                      ),
                      onPressed: () async {
                        await _memoryService.deleteEpisode(
                          widget.persona.id,
                          ep.id,
                        );
                        await _loadMemory();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  ep.summary,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (ep.entities.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: ep.entities
                        .map((ent) => Chip(
                              avatar: const Icon(Icons.person_outline_rounded, size: 13),
                              label: Text(ent, style: const TextStyle(fontSize: 11)),
                              visualDensity: VisualDensity.compact,
                            ))
                        .toList(),
                  ),
                ],
                if (ep.replySnippet.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Reply: "${ep.replySnippet}"',
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  _formatDate(ep.timestamp),
                  style: const TextStyle(fontSize: 10.5, color: Colors.grey),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
