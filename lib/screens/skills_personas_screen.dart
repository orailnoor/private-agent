import 'package:flutter/material.dart';
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/custom_skill.dart';
import '../models/persona_memory.dart';
import '../services/ai_service.dart';
import '../services/custom_skill_service.dart';
import '../services/in_app_hitl_service.dart';
import '../services/persona_memory_service.dart';
import '../services/persona_service.dart';
import '../services/routine_scheduler_service.dart';
import '../services/routine_service.dart';
import '../services/task_queue_service.dart';
import '../services/trigger_registry.dart';
import '../widgets/ai_composer_sheet.dart';
import '../widgets/compact_hub_ui.dart';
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
  String _routineFilter = 'All';
  String? _triggeringRoutineId;

  final TextEditingController _personaSearchCtrl = TextEditingController();
  final TextEditingController _skillSearchCtrl = TextEditingController();
  final TextEditingController _routineSearchCtrl = TextEditingController();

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
    _routineService.routinesChangedNotifier.addListener(_handleRoutinesChanged);
    _loadData();
  }

  void _handleTabChange() {
    if (mounted) setState(() {});
  }

  void _handleMemoryChanged() {
    if (mounted) _loadData();
  }

  void _handleRoutinesChanged() {
    if (mounted) {
      setState(() {
        _routines = _routineService.getAllRoutines();
      });
    }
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
    _personaService.autoPersonaModeNotifier
        .removeListener(_handleAutoModeChanged);
    _routineService.routinesChangedNotifier
        .removeListener(_handleRoutinesChanged);
    _personaSearchCtrl.dispose();
    _skillSearchCtrl.dispose();
    _routineSearchCtrl.dispose();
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
      case 'folder':
        return Icons.folder_rounded;
      case 'mic':
        return Icons.mic_rounded;
      case 'flashlight_on':
        return Icons.flashlight_on_rounded;
      case 'location_on':
        return Icons.location_on_rounded;
      case 'notifications':
        return Icons.notifications_rounded;
      case 'memory':
        return Icons.memory_rounded;
      case 'content_paste':
        return Icons.content_paste_rounded;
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

  void _openRoutineEditor([AutonomousRoutine? routineToEdit]) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RoutineEditorScreen(routineToEdit: routineToEdit),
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

  Future<void> _handleNewAction() async {
    final currentIdx =
        (_tabController.animation?.value ?? _tabController.index).round();
    if (currentIdx == 2) {
      _openRoutineEditor();
      return;
    }

    final isSkillsTab = currentIdx == 1;
    final entityLabel = isSkillsTab ? 'Skill' : 'Persona';
    final palette = HubPalette.of(context);

    await HubLayout.showAdaptiveSheet<void>(
      context,
      maxWidth: 460,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'New $entityLabel',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Choose how you would like to create this ${entityLabel.toLowerCase()}.',
                style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
              ),
              const SizedBox(height: 12),
              CompactCard(
                borderColor: palette.borderActive.withValues(alpha: 0.45),
                backgroundColor: palette.accentBg,
                padding: const EdgeInsets.all(12),
                onTap: () {
                  Navigator.pop(ctx);
                  _openAiComposer(
                    entityType: isSkillsTab
                        ? AiComposerEntityType.skill
                        : AiComposerEntityType.persona,
                    mode: AiComposerMode.create,
                  );
                },
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: palette.filledPrimaryBg,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.auto_awesome_rounded,
                        color: palette.filledPrimaryFg,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$entityLabel with AI',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: palette.textPrimary,
                            ),
                          ),
                          Text(
                            'Describe your goal and let AI draft the full configuration',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: palette.accentFg,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              CompactCard(
                backgroundColor: palette.surfaceInset,
                padding: const EdgeInsets.all(12),
                onTap: () {
                  Navigator.pop(ctx);
                  if (isSkillsTab) {
                    _openSkillEditor();
                  } else {
                    _openPersonaEditor();
                  }
                },
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: palette.borderSubtle,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        isSkillsTab
                            ? Icons.edit_note_rounded
                            : Icons.person_add_outlined,
                        color: palette.textPrimary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Create Manually',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: palette.textPrimary,
                            ),
                          ),
                          Text(
                            'Start from a blank visual form or JSON schema',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: palette.textSecondary,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showPersonaSkillsPreview(
    AgentPersona persona,
    Map<String, String> skillNames,
  ) {
    final palette = HubPalette.of(context);
    HubLayout.showAdaptiveSheet<void>(
      context,
      maxWidth: 460,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.bolt_rounded, size: 18, color: palette.accentFg),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${persona.name} — Scoped Skills (${persona.assignedSkillIds.length})',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (persona.assignedSkillIds.isEmpty)
                Text(
                  'No skills assigned.',
                  style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: persona.assignedSkillIds
                          .map(
                            (id) => MicroMetaPill(
                              icon: Icons.bolt_rounded,
                              label: skillNames[id] ?? id,
                              fg: palette.accentFg,
                              bg: palette.accentBg,
                            ),
                          )
                          .toList(),
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _openPersonaEditor(persona);
                  },
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('Manage in Editor'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
    final palette = HubPalette.of(context);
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
                  color: palette.warningBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Referenced by:\n${refWarnings.join('\n')}',
                  style: TextStyle(fontSize: 12, color: palette.warningFg),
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
            child: Text('Delete', style: TextStyle(color: palette.dangerFg)),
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
    final palette = HubPalette.of(context);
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
                style: TextStyle(fontSize: 12, color: palette.warningFg),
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
            child: Text('Delete', style: TextStyle(color: palette.dangerFg)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _personaService.deletePersona(persona.id);
      await _loadData();
    }
  }

  Future<void> _confirmDeleteRoutine(AutonomousRoutine routine) async {
    final palette = HubPalette.of(context);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Routine?'),
        content: Text('Are you sure you want to delete "${routine.name}"?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete', style: TextStyle(color: palette.dangerFg)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _schedulerService.cancelRoutine(routine.id);
      await _routineService.deleteRoutine(routine.id);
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
    final palette = HubPalette.of(context);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 50,
        centerTitle: false,
        title: Text(
          'Personas & Skills Hub',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 16.5,
            color: palette.textPrimary,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          AppBarActionPill(
            icon: Icons.add_rounded,
            label: 'New',
            tooltip: 'Create new item',
            onPressed: _handleNewAction,
          ),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert_rounded, color: palette.textPrimary),
            tooltip: 'Hub Actions',
            onSelected: (val) {
              if (val == 'export_all') _openTransferHub(tabIndex: 0);
              if (val == 'import_bundle') _openTransferHub(tabIndex: 1);
              if (val == 'reset_defaults') _confirmResetDefaults();
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(
                value: 'export_all',
                child: Row(children: [
                  Icon(Icons.upload_file_rounded, size: 18),
                  SizedBox(width: 8),
                  Text('Export Bundle...'),
                ]),
              ),
              const PopupMenuItem(
                value: 'import_bundle',
                child: Row(children: [
                  Icon(Icons.download_for_offline_rounded, size: 18),
                  SizedBox(width: 8),
                  Text('Import Bundle...'),
                ]),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'reset_defaults',
                child: Row(children: [
                  Icon(Icons.restore_rounded,
                      size: 18, color: palette.warningFg),
                  const SizedBox(width: 8),
                  const Text('Reset All Defaults'),
                ]),
              ),
            ],
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(42),
          child: Container(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: palette.borderSubtle, width: 1),
              ),
            ),
            child: TabBar(
              controller: _tabController,
              indicatorWeight: 2.5,
              labelColor: palette.accentFg,
              unselectedLabelColor: palette.textSecondary,
              labelStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
              unselectedLabelStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
              tabs: const [
                Tab(
                  height: 40,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.psychology_rounded, size: 16),
                      SizedBox(width: 5),
                      Flexible(
                        child: Text('Personas', overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ),
                Tab(
                  height: 40,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.auto_stories_rounded, size: 16),
                      SizedBox(width: 5),
                      Flexible(
                        child: Text('Skills', overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ),
                Tab(
                  height: 40,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.repeat_rounded, size: 16),
                      SizedBox(width: 5),
                      Flexible(
                        child: Text('Routines', overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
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
    );
  }

  Widget _buildStatusHeader() {
    final palette = HubPalette.of(context);
    final activePersona = _personas.cast<AgentPersona?>().firstWhere(
          (p) => p?.id == _activePersonaId,
          orElse: () => _personas.isNotEmpty ? _personas.first : null,
        );
    final enabledSkills = _skills.where((s) => s.isEnabled).length;
    final activeRoutines = _routines.where((r) => r.isEnabled).length;
    final totalDrafts = _draftSkills.length + _draftPersonas.length;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: palette.surfaceHeader,
        border: Border(
          bottom: BorderSide(color: palette.borderSubtle, width: 1),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            MicroMetaPill(
              icon: _isAutoPersonaMode
                  ? Icons.auto_awesome_rounded
                  : Icons.push_pin_rounded,
              label: _isAutoPersonaMode
                  ? 'Auto (${activePersona?.name ?? 'Default'})'
                  : 'Pinned: ${activePersona?.name ?? 'Default'}',
              fg: palette.accentFg,
              bg: palette.accentBg,
              onTap: () async {
                await _personaService.setAutoPersonaMode(!_isAutoPersonaMode);
                if (mounted) {
                  setState(() {
                    _isAutoPersonaMode = _personaService.isAutoPersonaMode;
                    _activePersonaId = _personaService.getActivePersona().id;
                  });
                }
              },
            ),
            const SizedBox(width: 6),
            MicroMetaPill(
              icon: Icons.bolt_rounded,
              label: '$enabledSkills/${_skills.length} Skills',
              fg: palette.tealFg,
              bg: palette.tealBg,
            ),
            const SizedBox(width: 6),
            MicroMetaPill(
              icon: Icons.repeat_rounded,
              label: '$activeRoutines/${_routines.length} Routines',
              fg: palette.infoFg,
              bg: palette.infoBg,
            ),
            if (totalDrafts > 0) ...[
              const SizedBox(width: 6),
              MicroMetaPill(
                icon: Icons.science_rounded,
                label:
                    '$totalDrafts AI Draft${totalDrafts > 1 ? "s" : ""} Ready',
                fg: palette.warningFg,
                bg: palette.warningBg,
                onTap: () {
                  if (_draftSkills.isNotEmpty) {
                    _evaluateDraftSkill(_draftSkills.first);
                  } else if (_draftPersonas.isNotEmpty) {
                    _evaluateDraftPersona(_draftPersonas.first);
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChipBar({
    required List<String> options,
    required String selected,
    required ValueChanged<String> onSelected,
  }) {
    final palette = HubPalette.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: options.map((opt) {
          final isSelected = selected == opt;
          return Padding(
            padding: const EdgeInsets.only(right: 6),
            child: InkWell(
              onTap: () => onSelected(opt),
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: isSelected
                      ? palette.filledPrimaryBg
                      : palette.surfaceInset,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: isSelected
                        ? palette.filledPrimaryBg
                        : palette.borderSubtle,
                  ),
                ),
                child: Text(
                  opt,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: isSelected
                        ? palette.filledPrimaryFg
                        : palette.textSecondary,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildSearchField({
    required TextEditingController controller,
    required String hintText,
  }) {
    final palette = HubPalette.of(context);
    return TextField(
      controller: controller,
      onChanged: (_) => setState(() {}),
      style: TextStyle(fontSize: 13, color: palette.textPrimary),
      decoration: palette.inputDecoration(
        hintText: hintText,
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 18,
          color: palette.textSecondary,
        ),
        suffixIcon: controller.text.isNotEmpty
            ? IconButton(
                icon: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: palette.textSecondary,
                ),
                onPressed: () {
                  controller.clear();
                  setState(() {});
                },
              )
            : null,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
    );
  }

  // --- TAB 1: AGENT PERSONAS ---
  Widget _buildPersonasTab() {
    final palette = HubPalette.of(context);
    final skillNames = {for (final s in _skills) s.id: s.name};
    final query = _personaSearchCtrl.text.trim().toLowerCase();

    final filtered = _personas.where((p) {
      final matchesQuery = query.isEmpty ||
          p.name.toLowerCase().contains(query) ||
          p.description.toLowerCase().contains(query);
      final hasDraft = _draftPersonas.any((d) => d.draftOfPersonaId == p.id);
      if (_personaFilter == 'Active' && p.id != _activePersonaId) return false;
      if (_personaFilter == 'Has Draft' && !hasDraft) return false;
      return matchesQuery;
    }).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isTablet = width >= HubLayout.tabletBreakpoint;
        final columns = HubLayout.hubColumnsForWidth(width);
        final hPad = isTablet ? 16.0 : 12.0;

        final autoSelectStrip = CompactCard(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          borderRadius: 10,
          child: Row(
            children: [
              Icon(
                Icons.auto_awesome_rounded,
                size: 16,
                color: _isAutoPersonaMode
                    ? palette.accentFg
                    : palette.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Auto-Select Best Persona',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              SizedBox(
                height: 30,
                child: Switch(
                  value: _isAutoPersonaMode,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (val) async {
                    await _personaService.setAutoPersonaMode(val);
                    if (mounted) {
                      setState(() {
                        _isAutoPersonaMode = val;
                        _activePersonaId =
                            _personaService.getActivePersona().id;
                      });
                    }
                  },
                ),
              ),
            ],
          ),
        );

        final searchField = _buildSearchField(
          controller: _personaSearchCtrl,
          hintText: 'Search personas...',
        );
        final filterBar = _buildFilterChipBar(
          options: const ['All', 'Active', 'Has Draft'],
          selected: _personaFilter,
          onSelected: (f) => setState(() => _personaFilter = f),
        );

        final controlsSliver = SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 6),
            child: isTablet
                ? Row(
                    children: [
                      SizedBox(width: 240, child: autoSelectStrip),
                      const SizedBox(width: 10),
                      Expanded(child: searchField),
                      const SizedBox(width: 10),
                      filterBar,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      autoSelectStrip,
                      const SizedBox(height: 8),
                      searchField,
                      const SizedBox(height: 8),
                      filterBar,
                    ],
                  ),
          ),
        );

        if (filtered.isEmpty) {
          return CustomScrollView(
            slivers: [
              controlsSliver,
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No personas match your search or filter.',
                      style: TextStyle(
                        fontSize: 13,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        final cards = filtered
            .map((p) => _buildPersonaCard(p, skillNames))
            .toList();

        return CustomScrollView(
          slivers: [
            controlsSliver,
            HubLayout.buildResponsiveGridSliver(
              children: cards,
              columns: columns,
              horizontalPadding: hPad,
              equalizeRowHeight: columns > 1,
            ),
          ],
        );
      },
    );
  }

  Widget _buildPersonaCard(
    AgentPersona persona,
    Map<String, String> skillNames,
  ) {
    final palette = HubPalette.of(context);
    final isActive = persona.id == _activePersonaId;
    final isPinned = !_isAutoPersonaMode && isActive;
    final draftPersona = _draftPersonas
        .cast<AgentPersona?>()
        .firstWhere((d) => d?.draftOfPersonaId == persona.id, orElse: () => null);
    final mem = _personaMemories[persona.id];
    final memLabel = !persona.memoryConfig.enabled
        ? 'Mem Off'
        : (mem != null && !mem.isEmpty
            ? '${mem.coreFacts.length}F · ${mem.entityProfiles.length}C · ${mem.episodes.length}E'
            : 'Mem Ready');

    return CompactCard(
      isHighlighted: isPinned,
      onTap: () => _openPersonaEditor(persona),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: palette.accentBg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _getIconData(persona.avatarIcon),
                        color: palette.accentFg,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  persona.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14.5,
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ),
                              if (persona.isDefault) ...[
                                const SizedBox(width: 6),
                                MicroMetaPill(
                                  label: 'Default',
                                  fg: palette.textSecondary,
                                  bg: palette.neutralChipBg,
                                  borderColor: palette.borderSubtle,
                                ),
                              ],
                              if (draftPersona != null) ...[
                                const SizedBox(width: 6),
                                MicroMetaPill(
                                  label: 'DRAFT',
                                  fg: palette.warningFg,
                                  bg: palette.warningBg,
                                ),
                              ],
                            ],
                          ),
                          if (persona.description.trim().isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              persona.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: palette.textSecondary,
                                height: 1.3,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (isPinned)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(
                          color: palette.filledPrimaryBg,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          'PINNED',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: palette.filledPrimaryFg,
                          ),
                        ),
                      )
                    else
                      OutlinedButton(
                        onPressed: () async {
                          await _personaService.pinPersona(persona.id);
                          if (mounted) {
                            setState(() {
                              _isAutoPersonaMode = false;
                              _activePersonaId = persona.id;
                            });
                          }
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: palette.accentFg,
                          side: BorderSide(color: palette.borderSubtle),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 0),
                          minimumSize: const Size(0, 28),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          _isAutoPersonaMode ? 'Pin' : 'Activate',
                          style: const TextStyle(
                              fontSize: 11.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 5,
                  children: [
                    MicroMetaPill(
                      icon: Icons.bolt_rounded,
                      label:
                          '${persona.assignedSkillIds.length} skill${persona.assignedSkillIds.length == 1 ? '' : 's'}',
                      fg: palette.accentFg,
                      bg: palette.accentBg,
                      onTap: () =>
                          _showPersonaSkillsPreview(persona, skillNames),
                    ),
                    MicroMetaPill(
                      icon: Icons.memory_rounded,
                      label: memLabel,
                      fg: persona.memoryConfig.enabled
                          ? palette.tealFg
                          : palette.textSecondary,
                      bg: persona.memoryConfig.enabled
                          ? palette.tealBg
                          : palette.neutralChipBg,
                      onTap: () => _openPersonaMemory(persona),
                    ),
                    if (persona.temperatureOverride != null)
                      MicroMetaPill(
                        icon: Icons.thermostat_rounded,
                        label:
                            'Temp ${persona.temperatureOverride!.toStringAsFixed(1)}',
                        fg: palette.infoFg,
                        bg: palette.infoBg,
                      ),
                  ],
                ),
                if (draftPersona != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: palette.warningBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: palette.warningFg.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.science_rounded,
                            size: 15, color: palette.warningFg),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'AI draft ready for review',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            foregroundColor: palette.warningFg,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 28),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _evaluateDraftPersona(draftPersona),
                          child: const Text(
                            'Evaluate',
                            style: TextStyle(
                                fontSize: 11.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          CompactActionFooter(
            actions: [
              HubRowAction(
                icon: Icons.memory_rounded,
                label: 'Memory',
                onPressed: () => _openPersonaMemory(persona),
              ),
              HubRowAction(
                icon: Icons.auto_awesome_rounded,
                label: 'Enhance',
                isHighlighted: true,
                onPressed: () => _openAiComposer(
                  entityType: AiComposerEntityType.persona,
                  mode: AiComposerMode.enhance,
                  targetPersona: persona,
                ),
              ),
              HubRowAction(
                icon: Icons.edit_rounded,
                label: 'Edit',
                onPressed: () => _openPersonaEditor(persona),
              ),
            ],
            overflowActions: [
              HubOverflowAction(
                value: 'export',
                icon: Icons.ios_share_rounded,
                label: 'Export Bundle',
                onSelected: () => _openTransferHub(
                  tabIndex: 0,
                  personaIds: {persona.id},
                ),
              ),
              if (persona.hasRollback)
                HubOverflowAction(
                  value: 'rollback',
                  icon: Icons.history_rounded,
                  label: 'Rollback Previous',
                  onSelected: () => _confirmRollbackPersona(persona),
                ),
              if (!persona.isDefault && _personas.length > 1)
                HubOverflowAction(
                  value: 'delete',
                  icon: Icons.delete_outline_rounded,
                  label: 'Delete Persona',
                  isDestructive: true,
                  onSelected: () => _confirmDeletePersona(persona),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // --- TAB 2: SKILLS LIBRARY ---
  Widget _buildSkillsTab() {
    final palette = HubPalette.of(context);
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

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isTablet = width >= HubLayout.tabletBreakpoint;
        final columns = HubLayout.hubColumnsForWidth(width);
        final hPad = isTablet ? 16.0 : 12.0;

        final searchField = _buildSearchField(
          controller: _skillSearchCtrl,
          hintText: 'Search skills, descriptions, or triggers...',
        );
        final filterBar = _buildFilterChipBar(
          options: categories,
          selected: categories.contains(_selectedCategory)
              ? _selectedCategory
              : 'All',
          onSelected: (cat) => setState(() => _selectedCategory = cat),
        );

        final controlsSliver = SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 6),
            child: isTablet
                ? Row(
                    children: [
                      Expanded(flex: 2, child: searchField),
                      const SizedBox(width: 10),
                      Expanded(flex: 3, child: filterBar),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      searchField,
                      const SizedBox(height: 8),
                      filterBar,
                    ],
                  ),
          ),
        );

        if (filteredSkills.isEmpty) {
          return CustomScrollView(
            slivers: [
              controlsSliver,
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No skills match your search or category.',
                      style: TextStyle(
                        fontSize: 13,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        final cards = filteredSkills.map(_buildSkillCard).toList();

        return CustomScrollView(
          slivers: [
            controlsSliver,
            HubLayout.buildResponsiveGridSliver(
              children: cards,
              columns: columns,
              horizontalPadding: hPad,
              equalizeRowHeight: false,
            ),
          ],
        );
      },
    );
  }

  Widget _buildSkillCard(CustomSkill skill) {
    final palette = HubPalette.of(context);
    final draftSkill = _draftSkills.cast<CustomSkill?>().firstWhere(
          (d) => d?.draftOfSkillId == skill.id,
          orElse: () => null,
        );
    final hasConfirmation = skill.steps.any((st) => st.requiresConfirmation);
    final subSkillCount = skill.referencedSkillIds.length;

    return CompactCard(
      borderColor: draftSkill != null
          ? palette.warningFg.withValues(alpha: 0.65)
          : null,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          childrenPadding: EdgeInsets.zero,
          leading: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color:
                  skill.isEnabled ? palette.accentBg : palette.neutralChipBg,
              shape: BoxShape.circle,
            ),
            child: Icon(
              _getIconData(skill.icon),
              color:
                  skill.isEnabled ? palette.accentFg : palette.textSecondary,
              size: 18,
            ),
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  skill.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              if (hasConfirmation)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Icon(
                    Icons.shield_rounded,
                    size: 14,
                    color: palette.warningFg,
                  ),
                ),
              if (draftSkill != null) ...[
                const SizedBox(width: 6),
                MicroMetaPill(
                  label: 'DRAFT',
                  fg: palette.warningFg,
                  bg: palette.warningBg,
                ),
              ],
            ],
          ),
          subtitle: Text(
            '${skill.category} · ${skill.steps.length} steps · ${skill.parameters.length} vars${subSkillCount > 0 ? ' · +$subSkillCount sub' : ''}',
            style: TextStyle(fontSize: 11.5, color: palette.textSecondary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: SizedBox(
            height: 30,
            child: Switch(
              value: skill.isEnabled,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: (val) async {
                await _skillService.toggleSkill(skill.id, val);
                await _loadData();
              },
            ),
          ),
          children: [
            Divider(height: 1, thickness: 1, color: palette.borderSubtle),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (skill.description.trim().isNotEmpty)
                    Text(
                      skill.description,
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textSecondary,
                        height: 1.35,
                      ),
                    ),
                  if (skill.parameters.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: skill.parameters
                          .map(
                            (p) => MicroMetaPill(
                              label: '{${p.name}}',
                              fg: palette.accentFg,
                              bg: palette.accentBg,
                              monospace: true,
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  if (draftSkill != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: palette.warningBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: palette.warningFg.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.science_rounded,
                              size: 15, color: palette.warningFg),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'AI Enhanced copy ready to evaluate',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              foregroundColor: palette.warningFg,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () => _evaluateDraftSkill(draftSkill),
                            child: const Text(
                              'Evaluate',
                              style: TextStyle(
                                  fontSize: 11.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    'Recipe SOP Steps',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  ...skill.steps.asMap().entries.map(
                        (entry) => Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${entry.key + 1}. ',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11.5,
                                  color: palette.accentFg,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  entry.value.isComposableReference
                                      ? '${entry.value.instruction} [Reuses: ${entry.value.referencedSkillId}]'
                                      : entry.value.instruction,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ),
                              if (entry.value.requiresConfirmation)
                                Icon(
                                  Icons.shield_rounded,
                                  size: 13,
                                  color: palette.warningFg,
                                ),
                            ],
                          ),
                        ),
                      ),
                ],
              ),
            ),
            CompactActionFooter(
              actions: [
                HubRowAction(
                  icon: Icons.auto_awesome_rounded,
                  label: 'Enhance',
                  isHighlighted: true,
                  onPressed: () => _openAiComposer(
                    entityType: AiComposerEntityType.skill,
                    mode: AiComposerMode.enhance,
                    targetSkill: skill,
                  ),
                ),
                HubRowAction(
                  icon: Icons.edit_rounded,
                  label: 'Edit Recipe',
                  onPressed: () => _openSkillEditor(skill),
                ),
              ],
              overflowActions: [
                HubOverflowAction(
                  value: 'export',
                  icon: Icons.ios_share_rounded,
                  label: 'Export Bundle',
                  onSelected: () => _openTransferHub(
                    tabIndex: 0,
                    skillIds: {skill.id},
                  ),
                ),
                if (skill.hasRollback)
                  HubOverflowAction(
                    value: 'rollback',
                    icon: Icons.history_rounded,
                    label: 'Rollback Previous',
                    onSelected: () => _confirmRollbackSkill(skill),
                  ),
                if (!skill.isSystemTemplate)
                  HubOverflowAction(
                    value: 'delete',
                    icon: Icons.delete_outline_rounded,
                    label: 'Delete Skill',
                    isDestructive: true,
                    onSelected: () => _confirmDeleteSkill(skill),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // --- TAB 3: ROUTINES ---
  Widget _buildRoutinesTab() {
    final palette = HubPalette.of(context);
    if (_routines.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.repeat_rounded,
                  size: 56,
                  color: palette.textSecondary.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 14),
                Text(
                  'No Autonomous Routines Yet',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Create a routine to periodically automate WhatsApp replies, notifications, or custom device loops.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: palette.textSecondary, fontSize: 13),
                ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.filledPrimaryBg,
                    foregroundColor: palette.filledPrimaryFg,
                  ),
                  onPressed: () => _openRoutineEditor(),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Create Starter Routine'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final rankById = <String, int>{
      for (int i = 0; i < _routines.length; i++) _routines[i].id: i + 1,
    };
    final personaNames = {for (final p in _personas) p.id: p.name};
    final query = _routineSearchCtrl.text.trim().toLowerCase();
    final filteredRoutines = _routines.where((r) {
      if (_routineFilter == 'Enabled' && !r.isEnabled) return false;
      if (_routineFilter == 'Paused' && r.isEnabled) return false;
      if (query.isEmpty) return true;
      final personaLabel = (personaNames[r.personaId] ?? r.personaId).toLowerCase();
      return r.name.toLowerCase().contains(query) ||
          r.description.toLowerCase().contains(query) ||
          r.goalPrompt.toLowerCase().contains(query) ||
          personaLabel.contains(query);
    }).toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isTablet = width >= HubLayout.tabletBreakpoint;
        final columns = HubLayout.hubColumnsForWidth(width);
        final hPad = isTablet ? 16.0 : 12.0;

        final searchField = _buildSearchField(
          controller: _routineSearchCtrl,
          hintText: 'Search routines, goals, or persona...',
        );
        final filterBar = _buildFilterChipBar(
          options: const ['All', 'Enabled', 'Paused'],
          selected: _routineFilter,
          onSelected: (f) => setState(() => _routineFilter = f),
        );
        final Widget? reorderButton = _routines.length < 2
            ? null
            : OutlinedButton.icon(
                key: const Key('reorder_routines_button'),
                onPressed: _openReorderRoutinesSheet,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  side: BorderSide(color: palette.accentFg.withValues(alpha: 0.35)),
                  foregroundColor: palette.accentFg,
                  backgroundColor: palette.accentBg,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                icon: const Icon(Icons.swap_vert_rounded, size: 15),
                label: const Text(
                  'Reorder',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              );

        final controlsSliver = SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 6),
            child: isTablet
                ? Row(
                    children: [
                      Expanded(child: searchField),
                      const SizedBox(width: 10),
                      filterBar,
                      if (reorderButton != null) ...[
                        const SizedBox(width: 8),
                        reorderButton,
                      ],
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      searchField,
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(child: filterBar),
                          if (reorderButton != null) ...[
                            const SizedBox(width: 8),
                            reorderButton,
                          ],
                        ],
                      ),
                    ],
                  ),
          ),
        );

        if (filteredRoutines.isEmpty) {
          return CustomScrollView(
            slivers: [
              controlsSliver,
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'No routines match your search or filter.',
                      style: TextStyle(
                        fontSize: 13,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        final cards = filteredRoutines
            .map((r) => _buildRoutineCard(r, personaNames, rankById[r.id] ?? 1))
            .toList();

        return CustomScrollView(
          slivers: [
            controlsSliver,
            HubLayout.buildResponsiveGridSliver(
              children: cards,
              columns: columns,
              horizontalPadding: hPad,
              equalizeRowHeight: columns > 1,
            ),
          ],
        );
      },
    );
  }

  Widget _buildRoutineCard(
    AutonomousRoutine routine,
    Map<String, String> personaNames,
    int rankNumber,
  ) {
    final palette = HubPalette.of(context);
    final isTriggering = _triggeringRoutineId == routine.id;
    final personaLabel = personaNames[routine.personaId] ?? routine.personaId;
    final triggers = routine.enabledTriggers;
    final triggerSummary = triggers.isEmpty
        ? 'Manual only'
        : (triggers.length == 1
            ? TriggerRegistry().summarizeTrigger(triggers.first)
            : '${TriggerRegistry().summarizeTrigger(triggers.first)} +${triggers.length - 1}');
    final isAutoMode =
        routine.executionMode == RoutineExecutionMode.autonomous;

    return CompactCard(
      isHighlighted: routine.isEnabled,
      onTap: () => _openRoutineEditor(routine),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: routine.isEnabled
                            ? palette.accentBg
                            : palette.neutralChipBg,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.repeat_rounded,
                        color: routine.isEnabled
                            ? palette.accentFg
                            : palette.textSecondary,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            routine.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                              color: palette.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            routine.description.isNotEmpty
                                ? routine.description
                                : routine.goalPrompt,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textSecondary,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      key: Key('routine_rank_badge_${routine.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: routine.isEnabled
                            ? palette.accentBg
                            : palette.neutralChipBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: routine.isEnabled
                              ? palette.accentFg.withValues(alpha: 0.35)
                              : palette.borderSubtle,
                        ),
                      ),
                      child: Text(
                        '#$rankNumber',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: routine.isEnabled
                              ? palette.accentFg
                              : palette.textSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    SizedBox(
                      height: 30,
                      child: Switch(
                        value: routine.isEnabled,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onChanged: (val) async {
                          await _routineService.toggleRoutine(routine.id, val);
                          if (val) {
                            final refreshed =
                                _routineService.getRoutineById(routine.id) ??
                                    routine.copyWith(
                                      isEnabled: true,
                                      consecutiveFailures: 0,
                                      clearLastFailureReason: true,
                                    );
                            await _schedulerService.scheduleRoutine(refreshed);
                          } else {
                            await _schedulerService.cancelRoutine(routine.id);
                          }
                          await _loadData();
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 5,
                  children: [
                    MicroMetaPill(
                      icon: Icons.person_outline_rounded,
                      label: personaLabel,
                      fg: palette.textSecondary,
                      bg: palette.neutralChipBg,
                      borderColor: palette.borderSubtle,
                    ),
                    MicroMetaPill(
                      icon: isAutoMode
                          ? Icons.bolt_rounded
                          : Icons.verified_user_rounded,
                      label: isAutoMode ? 'Auto-Reply' : 'Supervised',
                      fg: isAutoMode ? palette.warningFg : palette.infoFg,
                      bg: isAutoMode ? palette.warningBg : palette.infoBg,
                    ),
                    MicroMetaPill(
                      icon: triggers.isEmpty
                          ? Icons.touch_app_outlined
                          : Icons.schedule_rounded,
                      label: triggerSummary,
                      fg: palette.accentFg,
                      bg: palette.accentBg,
                    ),
                    MicroMetaPill(
                      icon: routine.telegramNotifyLevel ==
                              RoutineTelegramNotifyLevel.off
                          ? Icons.notifications_off_outlined
                          : Icons.send_outlined,
                      label: 'TG: ${routine.telegramNotifyLevel.shortLabel}',
                      fg: routine.telegramNotifyLevel ==
                              RoutineTelegramNotifyLevel.off
                          ? palette.textSecondary
                          : palette.infoFg,
                      bg: routine.telegramNotifyLevel ==
                              RoutineTelegramNotifyLevel.off
                          ? palette.neutralChipBg
                          : palette.infoBg,
                      borderColor: routine.telegramNotifyLevel ==
                              RoutineTelegramNotifyLevel.off
                          ? palette.borderSubtle
                          : null,
                    ),
                    if (routine.lastRunStatus != null)
                      _buildLastRunStatusPill(routine, palette),
                    if (!routine.isEnabled && routine.consecutiveFailures > 0)
                      MicroMetaPill(
                        icon: Icons.pause_circle_outline_rounded,
                        label:
                            'Auto-paused (${routine.consecutiveFailures} failures)',
                        fg: palette.warningFg,
                        bg: palette.warningBg,
                      ),
                  ],
                ),
              ],
            ),
          ),
          ValueListenableBuilder<TaskQueueSnapshot>(
            valueListenable: TaskQueueService().snapshotNotifier,
            builder: (context, queueSnap, _) {
              QueuedTaskInfo? waitingForRoutine;
              for (final w in queueSnap.waitingTasks) {
                if (w.routineId == routine.id) {
                  waitingForRoutine = w;
                  break;
                }
              }
              final canAnswerInApp = waitingForRoutine != null &&
                  waitingForRoutine.hitlOrigin == 'in_app' &&
                  waitingForRoutine.checkpointId != null;

              return CompactActionFooter(
                actions: [
                  if (waitingForRoutine != null)
                    HubRowAction(
                      icon: Icons.mark_chat_unread_outlined,
                      label: canAnswerInApp ? 'Answer Prompt' : 'Waiting Reply',
                      isHighlighted: true,
                      onPressed: canAnswerInApp
                          ? () => InAppHitlService().showPendingPrompt(
                                waitingForRoutine!.checkpointId!,
                              )
                          : null,
                    )
                  else
                    HubRowAction(
                      icon: Icons.play_arrow_rounded,
                      label: isTriggering ? 'Running...' : 'Run Now',
                      isHighlighted: true,
                      isLoading: isTriggering,
                      onPressed: isTriggering
                          ? null
                          : () async {
                              setState(() => _triggeringRoutineId = routine.id);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                      'Triggering routine: "${routine.name}"...'),
                                ),
                              );
                              final res = await _schedulerService.triggerRoutine(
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
                    ),
                  HubRowAction(
                    icon: Icons.edit_rounded,
                    label: 'Edit',
                    onPressed: () => _openRoutineEditor(routine),
                  ),
                ],
                overflowActions: [
              HubOverflowAction(
                value: 'export',
                icon: Icons.ios_share_rounded,
                label: 'Export Bundle',
                onSelected: () => _openTransferHub(
                  tabIndex: 0,
                  routineIds: {routine.id},
                ),
              ),
                  HubOverflowAction(
                    value: 'delete',
                    icon: Icons.delete_outline_rounded,
                    label: 'Delete Routine',
                    isDestructive: true,
                    onSelected: () => _confirmDeleteRoutine(routine),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildLastRunStatusPill(AutonomousRoutine routine, HubPalette palette) {
    final status = routine.lastRunStatus ?? '';
    final bool isOk = status == 'success' || status == 'max_steps';
    final bool isNeutral = status == 'cancelled' ||
        status == 'postponed' ||
        status == 'skipped' ||
        status == 'hitl_timeout';
    final IconData icon = isOk
        ? Icons.check_circle_outline_rounded
        : (isNeutral
            ? Icons.pause_circle_outline_rounded
            : Icons.error_outline_rounded);
    final Color fg = isOk
        ? palette.successFg
        : (isNeutral ? palette.textSecondary : palette.dangerFg);
    final Color bg = isOk
        ? palette.successBg
        : (isNeutral ? palette.neutralChipBg : palette.dangerBg);
    return MicroMetaPill(
      icon: icon,
      label: 'Last: $status',
      fg: fg,
      bg: bg,
    );
  }

  Future<void> _openReorderRoutinesSheet() async {
    if (_routines.length < 2) return;
    final updated = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (_) => _RoutineReorderSheet(
        routines: _routines,
        onSave: (orderedIds) async {
          await _routineService.reorderRoutines(orderedIds);
          await _loadData();
        },
      ),
    );
    if (updated == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Routine execution order updated'),
        ),
      );
    }
  }
}

class _RoutineReorderSheet extends StatefulWidget {
  final List<AutonomousRoutine> routines;
  final Future<void> Function(List<String> orderedIds) onSave;

  const _RoutineReorderSheet({
    required this.routines,
    required this.onSave,
  });

  @override
  State<_RoutineReorderSheet> createState() => _RoutineReorderSheetState();
}

class _RoutineReorderSheetState extends State<_RoutineReorderSheet> {
  late final List<AutonomousRoutine> _working;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _working = List.of(widget.routines);
  }

  Future<void> _handleSave() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.onSave(_working.map((r) => r.id).toList());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save routine order: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);
    final maxHeight = MediaQuery.of(context).size.height * 0.78;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: palette.borderSubtle,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                Icon(Icons.low_priority_rounded, color: palette.accentFg, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Reorder Execution Sequence',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(false),
                  icon: const Icon(Icons.close_rounded, size: 20),
                  tooltip: 'Cancel',
                ),
              ],
            ),
            Text(
              'Drag handles to order execution priority (#1 runs first when multiple routines match a trigger or wait in queue).',
              style: TextStyle(fontSize: 12, color: palette.textSecondary),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ReorderableListView.builder(
                key: const Key('reorder_routines_listview'),
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                itemCount: _working.length,
                onReorder: (oldIndex, newIndex) {
                  setState(() {
                    if (newIndex > oldIndex) newIndex -= 1;
                    final moved = _working.removeAt(oldIndex);
                    _working.insert(newIndex, moved);
                  });
                },
                itemBuilder: (context, index) {
                  final routine = _working[index];
                  final triggers = routine.enabledTriggers;
                  final triggerSummary = triggers.isEmpty
                      ? 'Manual only'
                      : TriggerRegistry().summarizeTrigger(triggers.first);

                  return Container(
                    key: ValueKey(routine.id),
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: palette.surfaceCard,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.borderSubtle),
                    ),
                    child: Row(
                      children: [
                        Container(
                          key: Key('reorder_item_rank_${routine.id}'),
                          width: 32,
                          height: 28,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: routine.isEnabled
                                ? palette.accentBg
                                : palette.neutralChipBg,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '#${index + 1}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: routine.isEnabled
                                  ? palette.accentFg
                                  : palette.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      routine.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                  ),
                                  if (!routine.isEnabled) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: palette.neutralChipBg,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        'Paused',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                          color: palette.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                triggerSummary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        ReorderableDragStartListener(
                          index: index,
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Icon(
                              Icons.drag_handle_rounded,
                              key: Key('reorder_drag_${routine.id}'),
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(false),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: const Key('save_routine_order_button'),
                  onPressed: _saving ? null : _handleSave,
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.filledPrimaryBg,
                    foregroundColor: palette.filledPrimaryFg,
                  ),
                  icon: _saving
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_rounded, size: 17),
                  label: Text(_saving ? 'Saving...' : 'Save Order'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
