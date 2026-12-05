import 'package:flutter/material.dart';
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/custom_skill.dart';
import '../models/persona_memory.dart';
import '../services/ai_service.dart';
import '../services/custom_skill_service.dart';
import '../services/persona_memory_service.dart';
import '../services/persona_service.dart';
import '../services/routine_scheduler_service.dart';
import '../services/routine_service.dart';
import '../services/trigger_registry.dart';
import '../widgets/ai_composer_sheet.dart';
import 'evaluation_workbench_screen.dart';
import 'persona_editor_screen.dart';
import 'persona_memory_screen.dart';
import 'routine_editor_screen.dart';
import 'skill_editor_screen.dart';
import 'transfer_hub_screen.dart';

class SkillsPersonasScreen extends StatefulWidget {
  final int initialTabIndex;
  final AiService? aiService;

  const SkillsPersonasScreen({
    super.key,
    this.initialTabIndex = 0,
    this.aiService,
  });

  @override
  State<SkillsPersonasScreen> createState() => _SkillsPersonasScreenState();
}

class _SkillsPersonasScreenState extends State<SkillsPersonasScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final CustomSkillService _skillService = CustomSkillService();
  final PersonaService _personaService = PersonaService();
  final PersonaMemoryService _memoryService = PersonaMemoryService();
  final RoutineService _routineService = RoutineService();
  final RoutineSchedulerService _schedulerService = RoutineSchedulerService();
  late final AiService _aiService;

  List<AgentPersona> _personas = [];
  List<AgentPersona> _draftPersonas = [];
  Map<String, PersonaMemoryState> _personaMemories = {};
  List<CustomSkill> _skills = [];
  List<CustomSkill> _draftSkills = [];
  List<AutonomousRoutine> _routines = [];
  String _activePersonaId = '';
  bool _isAutoPersonaMode = true;
  String _selectedCategory = 'All';
  String _personaFilter = 'All';
  String? _triggeringRoutineId;

  final TextEditingController _personaSearchCtrl = TextEditingController();
  final TextEditingController _skillSearchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _aiService = widget.aiService ?? AiService();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTabIndex,
    );
    _tabController.addListener(_handleTabChange);
    _memoryService.memoryChangedNotifier.addListener(_handleMemoryChanged);
    _personaService.autoPersonaModeNotifier.addListener(_handleAutoModeChanged);
    _loadData();
  }

  void _handleTabChange() {
    if (mounted) setState(() {});
  }

  void _handleMemoryChanged() {
    if (mounted) _loadData();
  }

  void _handleAutoModeChanged() {
    if (mounted) {
      setState(() {
        _isAutoPersonaMode = _personaService.isAutoPersonaMode;
        _activePersonaId = _personaService.getActivePersona().id;
      });
    }
  }

  Future<void> _loadData() async {
    if (!_aiService.isConfigured) {
      await _aiService.init();
    }
    await _skillService.init();
    await _personaService.init();
    await _routineService.init();
    final personas = _personaService.getAllPersonas();
    final memories = <String, PersonaMemoryState>{};
    for (final p in personas) {
      memories[p.id] = await _memoryService.loadMemory(p.id);
    }
    if (!mounted) return;
    setState(() {
      _personas = personas;
      _draftPersonas = _personaService.getDraftPersonas();
      _personaMemories = memories;
      _skills = _skillService.getAllSkills(includeDisabled: true);
      _draftSkills = _skillService.getDraftSkills();
      _routines = _routineService.getAllRoutines();
      _activePersonaId = _personaService.getActivePersona().id;
      _isAutoPersonaMode = _personaService.isAutoPersonaMode;
    });
  }

  @override
  void dispose() {
    _tabController.removeListener(_handleTabChange);
    _tabController.dispose();
    _memoryService.memoryChangedNotifier.removeListener(_handleMemoryChanged);
    _personaService.autoPersonaModeNotifier.removeListener(_handleAutoModeChanged);
    _personaSearchCtrl.dispose();
    _skillSearchCtrl.dispose();
    super.dispose();
  }

  IconData _getIconData(String iconKey) {
    switch (iconKey) {
      case 'smart_toy':
        return Icons.smart_toy_rounded;
      case 'chat':
        return Icons.chat_bubble_outline_rounded;
      case 'settings_suggest':
        return Icons.settings_suggest_rounded;
      case 'play_circle_filled':
        return Icons.play_circle_fill_rounded;
      case 'wifi':
        return Icons.wifi_rounded;
      case 'alarm':
        return Icons.alarm_rounded;
      case 'shopping_cart':
        return Icons.shopping_cart_rounded;
      case 'email':
        return Icons.email_rounded;
      case 'navigation':
        return Icons.navigation_rounded;
      case 'photo_camera':
        return Icons.camera_alt_rounded;
      case 'account_balance':
        return Icons.account_balance_rounded;
      case 'work':
        return Icons.work_rounded;
      default:
        return Icons.star_rounded;
    }
  }

  void _openPersonaMemory(AgentPersona persona) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PersonaMemoryScreen(
          persona: persona,
          aiService: _aiService,
        ),
      ),
    ).then((_) => _loadData());
  }

  void _openPersonaEditor([AgentPersona? personaToEdit]) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PersonaEditorScreen(
          personaToEdit: personaToEdit,
          aiService: _aiService,
        ),
      ),
    ).then((_) => _loadData());
  }

  void _openSkillEditor([CustomSkill? skillToEdit]) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SkillEditorScreen(
          skillToEdit: skillToEdit,
          aiService: _aiService,
        ),
      ),
    ).then((_) => _loadData());
  }

  void _openTransferHub({
    int tabIndex = 0,
    Set<String> skillIds = const {},
    Set<String> personaIds = const {},
    Set<String> routineIds = const {},
  }) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TransferHubScreen(
          initialTabIndex: tabIndex,
          preselectedSkillIds: skillIds,
          preselectedPersonaIds: personaIds,
          preselectedRoutineIds: routineIds,
        ),
      ),
    ).then((_) => _loadData());
  }

  Future<void> _openAiComposer({
    required AiComposerEntityType entityType,
    required AiComposerMode mode,
    CustomSkill? targetSkill,
    AgentPersona? targetPersona,
  }) async {
    final outcome = await AiComposerSheet.show(
      context,
      entityType: entityType,
      mode: mode,
      aiService: _aiService,
      targetSkill: targetSkill,
      targetPersona: targetPersona,
    );
    if (outcome == null || !mounted) return;

    if (outcome.reuseExistingId != null) {
      if (entityType == AiComposerEntityType.skill) {
        final existing = _skillService.getSkillById(outcome.reuseExistingId!);
        if (existing != null) _openSkillEditor(existing);
      } else {
        final existing =
            _personaService.getPersonaById(outcome.reuseExistingId!);
        if (existing != null) _openPersonaEditor(existing);
      }
      return;
    }

    if (outcome.skill != null) {
      final candidate = outcome.skill!;
      final original = candidate.draftOfSkillId != null
          ? _skillService.getSkillById(candidate.draftOfSkillId!)
          : targetSkill;

      if (outcome.openEvaluator) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => EvaluationWorkbenchScreen(
              aiService: _aiService,
              candidateSkill: candidate,
              originalSkill: original,
              rationale: outcome.rationale,
              suggestedTestPrompts: outcome.suggestedTestPrompts,
            ),
          ),
        );
      } else if (outcome.openManualEditor) {
        _openSkillEditor(candidate);
        return;
      }
    } else if (outcome.persona != null) {
      final candidate = outcome.persona!;
      final original = candidate.draftOfPersonaId != null
          ? _personaService.getPersonaById(candidate.draftOfPersonaId!)
          : targetPersona;

      if (outcome.openEvaluator) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => EvaluationWorkbenchScreen(
              aiService: _aiService,
              candidatePersona: candidate,
              originalPersona: original,
              proposedNewSkills: outcome.proposedNewSkills,
              rationale: outcome.rationale,
              suggestedTestPrompts: outcome.suggestedTestPrompts,
            ),
          ),
        );
      } else if (outcome.openManualEditor) {
        for (final newSkill in outcome.proposedNewSkills) {
          await _skillService.saveSkill(newSkill);
        }
        if (mounted) _openPersonaEditor(candidate);
        return;
      }
    }
    await _loadData();
  }

  Future<void> _evaluateDraftSkill(CustomSkill draft) async {
    final original = draft.draftOfSkillId != null
        ? _skillService.getSkillById(draft.draftOfSkillId!)
        : null;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EvaluationWorkbenchScreen(
          aiService: _aiService,
          candidateSkill: draft,
          originalSkill: original,
          rationale: draft.enhancementRationale,
        ),
      ),
    );
    await _loadData();
  }

  Future<void> _evaluateDraftPersona(AgentPersona draft) async {
    final original = draft.draftOfPersonaId != null
        ? _personaService.getPersonaById(draft.draftOfPersonaId!)
        : null;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EvaluationWorkbenchScreen(
          aiService: _aiService,
          candidatePersona: draft,
          originalPersona: original,
          rationale: draft.enhancementRationale,
        ),
      ),
    );
    await _loadData();
  }

  Future<void> _confirmRollbackSkill(CustomSkill skill) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rollback Skill?'),
        content: Text(
            'Revert "${skill.name}" back to the version stored before the last AI switch?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Rollback')),
        ],
      ),
    );
    if (ok == true) {
      await _skillService.rollbackSkill(skill.id);
      await _loadData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Rolled back "${skill.name}".')),
        );
      }
    }
  }

  Future<void> _confirmRollbackPersona(AgentPersona persona) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rollback Persona?'),
        content: Text(
            'Revert "${persona.name}" back to the version stored before the last AI switch?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Rollback')),
        ],
      ),
    );
    if (ok == true) {
      await _personaService.rollbackPersona(persona.id);
      await _loadData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Rolled back "${persona.name}".')),
        );
      }
    }
  }

  Future<void> _confirmDeleteSkill(CustomSkill skill) async {
    final refs = _skillService.findReferences(
      skill.id,
      personas: _personas,
      routines: _routines,
    );

    final refWarnings = <String>[];
    if (refs.referencingSkills.isNotEmpty) {
      refWarnings.add(
          'Skills: ${refs.referencingSkills.map((s) => s.name).join(', ')}');
    }
    if (refs.referencingPersonas.isNotEmpty) {
      refWarnings.add(
          'Personas: ${refs.referencingPersonas.map((p) => p.name).join(', ')}');
    }
    if (refs.referencingRoutines.isNotEmpty) {
      refWarnings.add(
          'Routines: ${refs.referencingRoutines.map((r) => r.name).join(', ')}');
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${skill.name}"?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This skill will be removed from your library.'),
            if (refWarnings.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Referenced by:\n${refWarnings.join('\n')}',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _skillService.deleteSkill(skill.id);
      await _personaService.removeSkillReferences(skill.id);
      await _loadData();
    }
  }

  Future<void> _confirmDeletePersona(AgentPersona persona) async {
    final referencingRoutines =
        _routineService.findReferencingPersona(persona.id);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Persona'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Delete "${persona.name}"?'),
            if (referencingRoutines.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'Warning: Used by ${referencingRoutines.length} routine(s): ${referencingRoutines.map((r) => r.name).join(', ')}.',
                style: const TextStyle(fontSize: 12, color: Colors.orange),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _personaService.deletePersona(persona.id);
      await _loadData();
    }
  }

  Future<void> _confirmResetDefaults() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset All Templates?'),
        content: const Text(
          'This will restore all default skills and agent personas to their initial configurations.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.orange),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reset to Defaults'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _skillService.resetToDefaults();
      await _personaService.resetToDefaults();
      await _loadData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('All templates reset to defaults!')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Personas & Skills Hub',
            style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(Icons.import_export_rounded),
            tooltip: 'Import / Export Bundle',
            onPressed: () => _openTransferHub(tabIndex: 0),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            tooltip: 'Hub Actions',
            onSelected: (val) {
              if (val == 'export_all') _openTransferHub(tabIndex: 0);
              if (val == 'import_bundle') _openTransferHub(tabIndex: 1);
              if (val == 'reset_defaults') _confirmResetDefaults();
            },
            itemBuilder: (ctx) => const [
              PopupMenuItem(
                value: 'export_all',
                child: Row(children: [
                  Icon(Icons.upload_file_rounded, size: 18),
                  SizedBox(width: 8),
                  Text('Export Bundle...'),
                ]),
              ),
              PopupMenuItem(
                value: 'import_bundle',
                child: Row(children: [
                  Icon(Icons.download_for_offline_rounded, size: 18),
                  SizedBox(width: 8),
                  Text('Import Bundle...'),
                ]),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'reset_defaults',
                child: Row(children: [
                  Icon(Icons.restore_rounded, size: 18, color: Colors.orange),
                  SizedBox(width: 8),
                  Text('Reset All Defaults'),
                ]),
              ),
            ],
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.psychology_rounded), text: 'Agent Personas'),
            Tab(icon: Icon(Icons.auto_stories_rounded), text: 'Skills Library'),
            Tab(icon: Icon(Icons.repeat_rounded), text: 'Routines'),
          ],
        ),
      ),
      body: Column(
        children: [
          _buildStatusHeader(),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildPersonasTab(),
                _buildSkillsTab(),
                _buildRoutinesTab(),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: AnimatedBuilder(
        animation: _tabController,
        builder: (context, _) {
          final currentIdx =
              (_tabController.animation?.value ?? _tabController.index).round();
          if (currentIdx == 2) {
            return FloatingActionButton.extended(
              heroTag: 'hub_routine_fab',
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const RoutineEditorScreen()),
                ).then((_) => _loadData());
              },
              icon: const Icon(Icons.add_alarm_rounded),
              label: const Text('New Routine'),
            );
          }

          final isSkillsTab = currentIdx == 1;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              FloatingActionButton.small(
                heroTag: 'hub_manual_fab',
                tooltip: isSkillsTab ? 'Compose Manually' : 'Create Manually',
                onPressed: () =>
                    isSkillsTab ? _openSkillEditor() : _openPersonaEditor(),
                child: Icon(isSkillsTab
                    ? Icons.edit_note_rounded
                    : Icons.person_add_outlined),
              ),
              const SizedBox(height: 10),
              FloatingActionButton.extended(
                heroTag: 'hub_ai_fab',
                onPressed: () => _openAiComposer(
                  entityType: isSkillsTab
                      ? AiComposerEntityType.skill
                      : AiComposerEntityType.persona,
                  mode: AiComposerMode.create,
                ),
                icon: const Icon(Icons.auto_awesome_rounded),
                label: Text(isSkillsTab ? 'Skill with AI' : 'Persona with AI'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildStatusHeader() {
    final theme = Theme.of(context);
    final activePersona = _personas.cast<AgentPersona?>().firstWhere(
          (p) => p?.id == _activePersonaId,
          orElse: () => _personas.isNotEmpty ? _personas.first : null,
        );
    final enabledSkills = _skills.where((s) => s.isEnabled).length;
    final totalDrafts = _draftSkills.length + _draftPersonas.length;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.45),
        border: Border(
          bottom: BorderSide(color: Colors.grey.withOpacity(0.15)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () async {
                      await _personaService.setAutoPersonaMode(
                        !_isAutoPersonaMode,
                      );
                      if (mounted) {
                        setState(() {
                          _isAutoPersonaMode =
                              _personaService.isAutoPersonaMode;
                          _activePersonaId =
                              _personaService.getActivePersona().id;
                        });
                      }
                    },
                    child: _statusPill(
                      icon: _isAutoPersonaMode
                          ? Icons.auto_awesome_rounded
                          : Icons.push_pin_rounded,
                      label: _isAutoPersonaMode
                          ? 'Auto (${activePersona?.name ?? 'Default'})'
                          : 'Pinned: ${activePersona?.name ?? 'General Assistant'}',
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _statusPill(
                    icon: Icons.bolt_rounded,
                    label: '$enabledSkills/${_skills.length} Skills Active',
                    color: Colors.teal,
                  ),
                  if (totalDrafts > 0) ...[
                    const SizedBox(width: 8),
                    InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () {
                        if (_draftSkills.isNotEmpty) {
                          _evaluateDraftSkill(_draftSkills.first);
                        } else if (_draftPersonas.isNotEmpty) {
                          _evaluateDraftPersona(_draftPersonas.first);
                        }
                      },
                      child: _statusPill(
                        icon: Icons.science_rounded,
                        label: '$totalDrafts AI Draft${totalDrafts > 1 ? "s" : ""} Ready',
                        color: Colors.amber.shade800,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill({
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  // --- TAB 1: PERSONAS ---
  Widget _buildPersonasTab() {
    final skillNames = {for (final s in _skills) s.id: s.name};
    final query = _personaSearchCtrl.text.trim().toLowerCase();
    final activePersona = _personas.cast<AgentPersona?>().firstWhere(
          (p) => p?.id == _activePersonaId,
          orElse: () => _personas.isNotEmpty ? _personas.first : null,
        );

    final filtered = _personas.where((p) {
      final matchesQuery = query.isEmpty ||
          p.name.toLowerCase().contains(query) ||
          p.description.toLowerCase().contains(query);
      final hasDraft =
          _draftPersonas.any((d) => d.draftOfPersonaId == p.id);
      if (_personaFilter == 'Active' && p.id != _activePersonaId) return false;
      if (_personaFilter == 'Has Draft' && !hasDraft) return false;
      return matchesQuery;
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Card(
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            child: SwitchListTile(
              dense: true,
              secondary: Icon(
                Icons.auto_awesome_rounded,
                color: _isAutoPersonaMode
                    ? Theme.of(context).colorScheme.primary
                    : Colors.grey,
              ),
              title: const Text(
                'Auto-Select Best Persona',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
              ),
              subtitle: Text(
                _isAutoPersonaMode
                    ? 'Automatically routes each request to the best specialist (falls back to Default)'
                    : 'Pinned to ${activePersona?.name ?? 'selected persona'} across chat and Telegram',
                style: const TextStyle(fontSize: 11.5),
              ),
              value: _isAutoPersonaMode,
              onChanged: (val) async {
                await _personaService.setAutoPersonaMode(val);
                if (mounted) {
                  setState(() {
                    _isAutoPersonaMode = val;
                    _activePersonaId = _personaService.getActivePersona().id;
                  });
                }
              },
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: TextField(
            controller: _personaSearchCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              hintText: 'Search personas...',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            children: ['All', 'Active', 'Has Draft']
                .map((f) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(f, style: const TextStyle(fontSize: 12)),
                        selected: _personaFilter == f,
                        onSelected: (selected) {
                          if (selected) setState(() => _personaFilter = f);
                        },
                      ),
                    ))
                .toList(),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 140),
            itemCount: filtered.length,
            itemBuilder: (context, index) {
              final persona = filtered[index];
              final isActive = persona.id == _activePersonaId;
              final draftPersona = _draftPersonas
                  .cast<AgentPersona?>()
                  .firstWhere((d) => d?.draftOfPersonaId == persona.id,
                      orElse: () => null);

              final previewSkillNames = persona.assignedSkillIds
                  .take(3)
                  .map((id) => skillNames[id] ?? id)
                  .toList();
              final extraCount =
                  persona.assignedSkillIds.length - previewSkillNames.length;

              final isPinned = !_isAutoPersonaMode && isActive;
              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: isPinned
                        ? Theme.of(context).colorScheme.primary
                        : Colors.transparent,
                    width: 1.8,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .primary
                                  .withOpacity(0.12),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              _getIconData(persona.avatarIcon),
                              color: Theme.of(context).colorScheme.primary,
                              size: 24,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  persona.name,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16),
                                ),
                                Text(
                                  persona.description,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade600),
                                ),
                              ],
                            ),
                          ),
                          if (!_isAutoPersonaMode && isActive)
                            Chip(
                              label: const Text('PINNED',
                                  style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white)),
                              backgroundColor:
                                  Theme.of(context).colorScheme.primary,
                              padding: EdgeInsets.zero,
                            )
                          else
                            OutlinedButton(
                              onPressed: () async {
                                await _personaService.pinPersona(persona.id);
                                setState(() {
                                  _isAutoPersonaMode = false;
                                  _activePersonaId = persona.id;
                                });
                              },
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                              ),
                              child: Text(_isAutoPersonaMode ? 'Pin' : 'Activate'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          ...previewSkillNames.map((n) => Chip(
                                avatar: const Icon(Icons.bolt_rounded, size: 13),
                                label: Text(n,
                                    style: const TextStyle(fontSize: 11)),
                                visualDensity: VisualDensity.compact,
                              )),
                          if (extraCount > 0)
                            Chip(
                              label: Text('+$extraCount more',
                                  style: const TextStyle(fontSize: 11)),
                              visualDensity: VisualDensity.compact,
                            ),
                          if (persona.temperatureOverride != null)
                            Chip(
                              avatar:
                                  const Icon(Icons.thermostat_rounded, size: 13),
                              label: Text(
                                'Temp ${persona.temperatureOverride!.toStringAsFixed(1)}',
                                style: const TextStyle(fontSize: 11),
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                          if (persona.isDefault)
                            const Chip(
                              label: Text('Default',
                                  style: TextStyle(fontSize: 11)),
                              visualDensity: VisualDensity.compact,
                            ),
                          Builder(builder: (ctx) {
                            final mem = _personaMemories[persona.id];
                            final memLabel = !persona.memoryConfig.enabled
                                ? 'Memory Off'
                                : (mem != null && !mem.isEmpty
                                    ? '${mem.coreFacts.length}F • ${mem.entityProfiles.length}C • ${mem.episodes.length}E'
                                    : 'Memory Ready');
                            return ActionChip(
                              avatar: Icon(
                                Icons.memory_rounded,
                                size: 13,
                                color: persona.memoryConfig.enabled
                                    ? Theme.of(ctx).colorScheme.primary
                                    : Colors.grey,
                              ),
                              label: Text(
                                memLabel,
                                style: const TextStyle(fontSize: 11),
                              ),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => _openPersonaMemory(persona),
                            );
                          }),
                        ],
                      ),
                      if (draftPersona != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.amber.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: Colors.amber.withOpacity(0.4)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.science_rounded,
                                  size: 16, color: Colors.amber),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text(
                                  'AI Enhanced draft waiting for review',
                                  style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600),
                                ),
                              ),
                              FilledButton.tonal(
                                style: FilledButton.styleFrom(
                                    visualDensity: VisualDensity.compact),
                                onPressed: () =>
                                    _evaluateDraftPersona(draftPersona),
                                child: const Text('Evaluate & Switch',
                                    style: TextStyle(fontSize: 11.5)),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const Divider(height: 22),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 4,
                        children: [
                          TextButton.icon(
                            onPressed: () => _openPersonaMemory(persona),
                            icon: const Icon(Icons.memory_rounded, size: 16),
                            label: const Text('Memory'),
                          ),
                          TextButton.icon(
                            onPressed: () => _openAiComposer(
                              entityType: AiComposerEntityType.persona,
                              mode: AiComposerMode.enhance,
                              targetPersona: persona,
                            ),
                            icon:
                                const Icon(Icons.auto_awesome_rounded, size: 16),
                            label: const Text('Enhance with AI'),
                          ),
                          TextButton.icon(
                            onPressed: () => _openTransferHub(
                              tabIndex: 0,
                              personaIds: {persona.id},
                            ),
                            icon: const Icon(Icons.ios_share_rounded, size: 16),
                            label: const Text('Export'),
                          ),
                          if (persona.hasRollback)
                            TextButton.icon(
                              onPressed: () => _confirmRollbackPersona(persona),
                              icon: const Icon(Icons.history_rounded, size: 16),
                              label: const Text('Rollback'),
                            ),
                          TextButton.icon(
                            onPressed: () => _openPersonaEditor(persona),
                            icon: const Icon(Icons.edit_rounded, size: 16),
                            label: const Text('Edit'),
                          ),
                          if (!persona.isDefault && _personas.length > 1)
                            TextButton.icon(
                              onPressed: () => _confirmDeletePersona(persona),
                              icon: const Icon(Icons.delete_outline_rounded,
                                  size: 16, color: Colors.redAccent),
                              label: const Text('Delete',
                                  style: TextStyle(color: Colors.redAccent)),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // --- TAB 2: SKILLS ---
  Widget _buildSkillsTab() {
    final categories = [
      'All',
      ...{..._skills.map((s) => s.category)},
      if (_draftSkills.isNotEmpty) 'Has Draft',
    ];
    final query = _skillSearchCtrl.text.trim().toLowerCase();

    final filteredSkills = _skills.where((s) {
      final hasDraft = _draftSkills.any((d) => d.draftOfSkillId == s.id);
      if (_selectedCategory == 'Has Draft') {
        if (!hasDraft) return false;
      } else if (_selectedCategory != 'All' &&
          s.category != _selectedCategory) {
        return false;
      }
      if (query.isEmpty) return true;
      return s.name.toLowerCase().contains(query) ||
          s.description.toLowerCase().contains(query) ||
          s.triggerKeywords.any((k) => k.toLowerCase().contains(query));
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _skillSearchCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              hintText: 'Search skills, descriptions, or triggers...',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            children: categories
                .map((cat) => Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(cat, style: const TextStyle(fontSize: 12)),
                        selected: _selectedCategory == cat,
                        onSelected: (selected) {
                          if (selected) setState(() => _selectedCategory = cat);
                        },
                      ),
                    ))
                .toList(),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 140),
            itemCount: filteredSkills.length,
            itemBuilder: (context, index) {
              final skill = filteredSkills[index];
              final draftSkill = _draftSkills.cast<CustomSkill?>().firstWhere(
                    (d) => d?.draftOfSkillId == skill.id,
                    orElse: () => null,
                  );
              final hasConfirmation =
                  skill.steps.any((st) => st.requiresConfirmation);
              final subSkillCount = skill.referencedSkillIds.length;

              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: draftSkill != null
                        ? Colors.amber.withOpacity(0.6)
                        : Colors.transparent,
                    width: 1.4,
                  ),
                ),
                child: ExpansionTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(_getIconData(skill.icon),
                        color: Theme.of(context).colorScheme.primary, size: 20),
                  ),
                  title: Row(
                    children: [
                      Expanded(
                        child: Text(skill.name,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 14.5)),
                      ),
                      if (hasConfirmation)
                        const Padding(
                          padding: EdgeInsets.only(left: 4),
                          child: Icon(Icons.shield_rounded,
                              size: 15, color: Colors.amber),
                        ),
                      if (draftSkill != null)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.amber.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text('DRAFT',
                              style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.amber)),
                        ),
                    ],
                  ),
                  subtitle: Text(
                    '${skill.category} • ${skill.steps.length} Steps • ${skill.parameters.length} Vars${subSkillCount > 0 ? ' • Reuses $subSkillCount' : ''}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  trailing: Switch(
                    value: skill.isEnabled,
                    onChanged: (val) async {
                      await _skillService.toggleSkill(skill.id, val);
                      await _loadData();
                    },
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(skill.description,
                              style: const TextStyle(
                                  fontSize: 12.5, color: Colors.grey)),
                          if (skill.parameters.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: skill.parameters
                                  .map((p) => Chip(
                                        label: Text('{${p.name}}',
                                            style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontSize: 10.5)),
                                        visualDensity: VisualDensity.compact,
                                      ))
                                  .toList(),
                            ),
                          ],
                          if (draftSkill != null) ...[
                            const SizedBox(height: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                color: Colors.amber.withOpacity(0.14),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.science_rounded,
                                      size: 16, color: Colors.amber),
                                  const SizedBox(width: 8),
                                  const Expanded(
                                    child: Text(
                                      'AI Enhanced copy ready to evaluate',
                                      style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  FilledButton.tonal(
                                    style: FilledButton.styleFrom(
                                        visualDensity: VisualDensity.compact),
                                    onPressed: () =>
                                        _evaluateDraftSkill(draftSkill),
                                    child: const Text('Evaluate & Switch',
                                        style: TextStyle(fontSize: 11.5)),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          const Text('Recipe SOP Steps:',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 12)),
                          const SizedBox(height: 6),
                          ...skill.steps.asMap().entries.map((entry) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('${entry.key + 1}. ',
                                        style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12)),
                                    Expanded(
                                      child: Text(
                                        entry.value.isComposableReference
                                            ? '${entry.value.instruction} [Reuses: ${entry.value.referencedSkillId}]'
                                            : entry.value.instruction,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                    if (entry.value.requiresConfirmation)
                                      const Icon(Icons.shield_rounded,
                                          size: 14, color: Colors.amber),
                                  ],
                                ),
                              )),
                          const SizedBox(height: 12),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 4,
                            children: [
                              TextButton.icon(
                                onPressed: () => _openAiComposer(
                                  entityType: AiComposerEntityType.skill,
                                  mode: AiComposerMode.enhance,
                                  targetSkill: skill,
                                ),
                                icon: const Icon(Icons.auto_awesome_rounded,
                                    size: 16),
                                label: const Text('Enhance with AI'),
                              ),
                              TextButton.icon(
                                onPressed: () => _openTransferHub(
                                  tabIndex: 0,
                                  skillIds: {skill.id},
                                ),
                                icon: const Icon(Icons.ios_share_rounded,
                                    size: 16),
                                label: const Text('Export'),
                              ),
                              if (skill.hasRollback)
                                TextButton.icon(
                                  onPressed: () =>
                                      _confirmRollbackSkill(skill),
                                  icon: const Icon(Icons.history_rounded,
                                      size: 16),
                                  label: const Text('Rollback'),
                                ),
                              TextButton.icon(
                                onPressed: () => _openSkillEditor(skill),
                                icon: const Icon(Icons.edit_rounded, size: 16),
                                label: const Text('Edit Recipe'),
                              ),
                              if (!skill.isSystemTemplate)
                                TextButton.icon(
                                  onPressed: () => _confirmDeleteSkill(skill),
                                  icon: const Icon(Icons.delete_outline_rounded,
                                      size: 16, color: Colors.redAccent),
                                  label: const Text('Delete',
                                      style:
                                          TextStyle(color: Colors.redAccent)),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // --- TAB 3: ROUTINES (Visually Aligned) ---
  Widget _buildRoutinesTab() {
    if (_routines.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.repeat_rounded,
                  size: 64, color: Colors.grey.withOpacity(0.5)),
              const SizedBox(height: 16),
              const Text('No Autonomous Routines Yet',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 8),
              const Text(
                'Create a routine to periodically automate WhatsApp replies, notifications, or custom device loops.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey, fontSize: 13),
              ),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const RoutineEditorScreen()),
                  ).then((_) => _loadData());
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('Create Starter Routine'),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
      itemCount: _routines.length,
      itemBuilder: (context, index) {
        final routine = _routines[index];
        final isTriggering = _triggeringRoutineId == routine.id;

        return Card(
          margin: const EdgeInsets.only(bottom: 14),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: routine.isEnabled
                            ? Theme.of(context)
                                .colorScheme
                                .primary
                                .withOpacity(0.12)
                            : Colors.grey.withOpacity(0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.repeat_rounded,
                        color: routine.isEnabled
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            routine.name,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            routine.description.isNotEmpty
                                ? routine.description
                                : routine.goalPrompt,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 12, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: routine.isEnabled,
                      onChanged: (val) async {
                        await _routineService.toggleRoutine(routine.id, val);
                        if (val) {
                          await _schedulerService.scheduleRoutine(
                              routine.copyWith(isEnabled: true));
                        } else {
                          await _schedulerService.cancelRoutine(routine.id);
                        }
                        await _loadData();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    Chip(
                      avatar: const Icon(Icons.person_pin_rounded, size: 14),
                      label: Text(routine.personaId,
                          style: const TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                    ),
                    Chip(
                      avatar: Icon(
                        routine.executionMode == RoutineExecutionMode.autonomous
                            ? Icons.bolt_rounded
                            : Icons.verified_user_rounded,
                        size: 14,
                        color: routine.executionMode ==
                                RoutineExecutionMode.autonomous
                            ? Colors.amber
                            : Colors.blue,
                      ),
                      label: Text(
                        routine.executionMode == RoutineExecutionMode.autonomous
                            ? 'Auto-Reply'
                            : 'Supervised',
                        style: const TextStyle(fontSize: 11),
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                    if (routine.enabledTriggers.isEmpty)
                      const Chip(
                        avatar: Icon(Icons.touch_app_outlined, size: 14),
                        label: Text('Manual only', style: TextStyle(fontSize: 11)),
                        visualDensity: VisualDensity.compact,
                      )
                    else
                      ...routine.enabledTriggers.take(3).map(
                        (trigger) => Chip(
                          avatar: const Icon(Icons.bolt_rounded, size: 14),
                          label: Text(
                            TriggerRegistry().summarizeTrigger(trigger),
                            style: const TextStyle(fontSize: 11),
                          ),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    if (routine.enabledTriggers.length > 3)
                      Chip(
                        label: Text(
                          '+${routine.enabledTriggers.length - 3} more',
                          style: const TextStyle(fontSize: 11),
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    if (routine.lastRunStatus != null)
                      Chip(
                        avatar: Icon(
                          routine.lastRunStatus == 'success'
                              ? Icons.check_circle_outline_rounded
                              : Icons.error_outline_rounded,
                          size: 14,
                          color: routine.lastRunStatus == 'success'
                              ? Colors.green
                              : Colors.redAccent,
                        ),
                        label: Text(
                          'Last: ${routine.lastRunStatus}',
                          style: TextStyle(
                            fontSize: 11,
                            color: routine.lastRunStatus == 'success'
                                ? Colors.green
                                : Colors.redAccent,
                          ),
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                const Divider(height: 24),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  children: [
                    OutlinedButton.icon(
                      onPressed: isTriggering
                          ? null
                          : () async {
                              setState(
                                  () => _triggeringRoutineId = routine.id);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                    content: Text(
                                        'Triggering routine: "${routine.name}"...')),
                              );
                              final res =
                                  await _schedulerService.triggerRoutine(
                                routine.id,
                                isManual: true,
                              );
                              if (mounted) {
                                setState(() => _triggeringRoutineId = null);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                      content: Text('Routine completed: $res')),
                                );
                                await _loadData();
                              }
                            },
                      icon: isTriggering
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child:
                                  CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow_rounded, size: 16),
                      label: Text(isTriggering ? 'Running...' : 'Run Now'),
                    ),
                    TextButton.icon(
                      onPressed: () => _openTransferHub(
                        tabIndex: 0,
                        routineIds: {routine.id},
                      ),
                      icon: const Icon(Icons.ios_share_rounded, size: 16),
                      label: const Text('Export'),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                RoutineEditorScreen(routineToEdit: routine),
                          ),
                        ).then((_) => _loadData());
                      },
                      icon: const Icon(Icons.edit_rounded, size: 16),
                      label: const Text('Edit'),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline_rounded,
                          size: 18, color: Colors.redAccent),
                      tooltip: 'Delete Routine',
                      onPressed: () async {
                        final confirm = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Delete Routine?'),
                            content: Text(
                                'Are you sure you want to delete "${routine.name}"?'),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: const Text('Cancel')),
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Delete',
                                    style: TextStyle(color: Colors.red)),
                              ),
                            ],
                          ),
                        );
                        if (confirm == true) {
                          await _schedulerService.cancelRoutine(routine.id);
                          await _routineService.deleteRoutine(routine.id);
                          await _loadData();
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
