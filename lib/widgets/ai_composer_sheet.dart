import 'package:flutter/material.dart';
import '../models/agent_persona.dart';
import '../models/custom_skill.dart';
import '../services/ai_service.dart';
import '../services/custom_skill_service.dart';
import '../services/llm_composer_service.dart';
import '../services/persona_service.dart';

enum AiComposerEntityType { skill, persona }

enum AiComposerMode { create, enhance }

class AiComposerOutcome {
  final CustomSkill? skill;
  final AgentPersona? persona;
  final List<CustomSkill> proposedNewSkills;
  final String rationale;
  final List<String> suggestedTestPrompts;
  final bool openEvaluator;
  final bool openManualEditor;
  final String? reuseExistingId;
  final String? enhanceExistingId;

  const AiComposerOutcome({
    this.skill,
    this.persona,
    this.proposedNewSkills = const [],
    this.rationale = '',
    this.suggestedTestPrompts = const [],
    this.openEvaluator = false,
    this.openManualEditor = false,
    this.reuseExistingId,
    this.enhanceExistingId,
  });
}

class AiComposerSheet extends StatefulWidget {
  final AiComposerEntityType entityType;
  final AiComposerMode mode;
  final AiService aiService;
  final CustomSkill? targetSkill;
  final AgentPersona? targetPersona;
  final bool returnResultDirectly;

  const AiComposerSheet({
    super.key,
    required this.entityType,
    required this.mode,
    required this.aiService,
    this.targetSkill,
    this.targetPersona,
    this.returnResultDirectly = false,
  });

  static Future<AiComposerOutcome?> show(
    BuildContext context, {
    required AiComposerEntityType entityType,
    required AiComposerMode mode,
    required AiService aiService,
    CustomSkill? targetSkill,
    AgentPersona? targetPersona,
    bool returnResultDirectly = false,
  }) {
    return showModalBottomSheet<AiComposerOutcome>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => AiComposerSheet(
        entityType: entityType,
        mode: mode,
        aiService: aiService,
        targetSkill: targetSkill,
        targetPersona: targetPersona,
        returnResultDirectly: returnResultDirectly,
      ),
    );
  }

  @override
  State<AiComposerSheet> createState() => _AiComposerSheetState();
}

class _AiComposerSheetState extends State<AiComposerSheet> {
  late AiComposerMode _mode;
  CustomSkill? _enhanceSkillTarget;
  AgentPersona? _enhancePersonaTarget;

  final TextEditingController _promptController = TextEditingController();
  final TextEditingController _refineController = TextEditingController();
  final CustomSkillService _skillService = CustomSkillService();
  final PersonaService _personaService = PersonaService();
  late final LlmComposerService _composerService;

  bool _isGenerating = false;
  bool _includeRecentFailures = true;
  String? _error;

  SkillCompositionResult? _skillResult;
  PersonaCompositionResult? _personaResult;
  Set<String> _selectedProposedSkillIds = {};
  final List<ComposerTurn> _history = [];

  @override
  void initState() {
    super.initState();
    _mode = widget.mode;
    _enhanceSkillTarget = widget.targetSkill;
    _enhancePersonaTarget = widget.targetPersona;
    _composerService = LlmComposerService(widget.aiService);
  }

  @override
  void dispose() {
    _promptController.dispose();
    _refineController.dispose();
    super.dispose();
  }

  bool get _hasDraft => _skillResult != null || _personaResult != null;

  List<String> get _quickChips {
    if (_mode == AiComposerMode.enhance) {
      if (widget.entityType == AiComposerEntityType.skill) {
        return const [
          'Add safety confirmation gates',
          'Extract hardcoded values into variables',
          'Reuse existing sub-skills where possible',
          'Improve element hints & failure resilience',
        ];
      }
      return const [
        'Add strict confirmation safety rules',
        'Tighten scoped skills to prevent overlap',
        'Make instructions more concise and reliable',
      ];
    }
    if (widget.entityType == AiComposerEntityType.skill) {
      return const [
        'Send a Telegram message to a contact with confirmation',
        'Search Spotify and play an artist or playlist',
        'Open Gmail and compose an email draft',
      ];
    }
    return const [
      'Work Productivity agent for emails and quick tasks',
      'Safe Finance operator that confirms every transaction',
      'Evening Media & Entertainment assistant',
    ];
  }

  Future<void> _generateInitial() async {
    final text = _promptController.text.trim();
    if (_mode == AiComposerMode.create && text.isEmpty) {
      setState(() => _error = 'Please describe what you want to create.');
      return;
    }

    setState(() {
      _isGenerating = true;
      _error = null;
    });

    try {
      await _skillService.init();
      await _personaService.init();

      if (widget.entityType == AiComposerEntityType.skill) {
        final result = _mode == AiComposerMode.create
            ? await _composerService.generateSkillFromDescription(text)
            : await _composerService.enhanceSkill(
                _enhanceSkillTarget!,
                instruction: text,
                includeRecentFailures: _includeRecentFailures,
              );
        if (!mounted) return;
        setState(() {
          _skillResult = result;
          _history.add(ComposerTurn(
            role: 'user',
            summary: text.isEmpty ? 'Auto-audit & enhance' : text,
          ));
          _history.add(ComposerTurn(role: 'assistant', summary: result.rationale));
        });
      } else {
        final result = _mode == AiComposerMode.create
            ? await _composerService.generatePersonaFromDescription(text)
            : await _composerService.enhancePersona(
                _enhancePersonaTarget!,
                instruction: text,
                includeRecentFailures: _includeRecentFailures,
              );
        if (!mounted) return;
        setState(() {
          _personaResult = result;
          _selectedProposedSkillIds =
              result.proposedNewSkills.map((s) => s.id).toSet();
          _history.add(ComposerTurn(
            role: 'user',
            summary: text.isEmpty ? 'Auto-audit & enhance' : text,
          ));
          _history.add(ComposerTurn(role: 'assistant', summary: result.rationale));
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = _formatComposerError(e));
      }
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  Future<void> _refineDraft() async {
    final tweak = _refineController.text.trim();
    if (tweak.isEmpty) return;

    setState(() {
      _isGenerating = true;
      _error = null;
    });

    try {
      if (widget.entityType == AiComposerEntityType.skill &&
          _skillResult != null) {
        final updated = await _composerService.refineSkillComposition(
          currentDraft: _skillResult!.skill,
          refinementInstruction: tweak,
          history: _history,
        );
        if (!mounted) return;
        setState(() {
          _skillResult = updated;
          _refineController.clear();
          _history.add(ComposerTurn(role: 'user', summary: tweak));
          _history.add(ComposerTurn(role: 'assistant', summary: updated.rationale));
        });
      } else if (widget.entityType == AiComposerEntityType.persona &&
          _personaResult != null) {
        final updated = await _composerService.refinePersonaComposition(
          currentDraft: _personaResult!.persona,
          refinementInstruction: tweak,
          currentProposedSkills: _personaResult!.proposedNewSkills,
          history: _history,
        );
        if (!mounted) return;
        setState(() {
          _personaResult = updated;
          _selectedProposedSkillIds =
              updated.proposedNewSkills.map((s) => s.id).toSet();
          _refineController.clear();
          _history.add(ComposerTurn(role: 'user', summary: tweak));
          _history.add(ComposerTurn(role: 'assistant', summary: updated.rationale));
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = _formatComposerError(e));
      }
    } finally {
      if (mounted) setState(() => _isGenerating = false);
    }
  }

  String _formatComposerError(Object error) {
    if (error is FormatException) {
      return 'AI returned malformed or incomplete JSON (${error.message}). Please try again.';
    }
    return error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
  }

  Future<void> _finishWithSelection({
    required bool openEvaluator,
    required bool openManualEditor,
  }) async {
    if (_skillResult != null) {
      var skill = _skillResult!.skill;
      if (_mode == AiComposerMode.enhance &&
          !widget.returnResultDirectly &&
          openEvaluator) {
        skill = await _skillService.saveDraft(skill);
      }
      if (!mounted) return;
      Navigator.pop(
        context,
        AiComposerOutcome(
          skill: skill,
          rationale: _skillResult!.rationale,
          suggestedTestPrompts: _skillResult!.suggestedTestPrompts,
          openEvaluator: openEvaluator,
          openManualEditor: openManualEditor,
        ),
      );
      return;
    }

    if (_personaResult != null) {
      final chosenNewSkills = _personaResult!.proposedNewSkills
          .where((s) => _selectedProposedSkillIds.contains(s.id))
          .toList();
      final rejectedIds = _personaResult!.proposedNewSkills
          .where((s) => !_selectedProposedSkillIds.contains(s.id))
          .map((s) => s.id)
          .toSet();

      var persona = _personaResult!.persona.copyWith(
        assignedSkillIds: _personaResult!.persona.assignedSkillIds
            .where((id) => !rejectedIds.contains(id))
            .toList(),
      );

      if (_mode == AiComposerMode.enhance &&
          !widget.returnResultDirectly &&
          openEvaluator) {
        persona = await _personaService.saveDraft(persona);
      }
      if (!mounted) return;
      Navigator.pop(
        context,
        AiComposerOutcome(
          persona: persona,
          proposedNewSkills: chosenNewSkills,
          rationale: _personaResult!.rationale,
          suggestedTestPrompts: _personaResult!.suggestedTestPrompts,
          openEvaluator: openEvaluator,
          openManualEditor: openManualEditor,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isSkill = widget.entityType == AiComposerEntityType.skill;
    final targetName =
        isSkill ? _enhanceSkillTarget?.name : _enhancePersonaTarget?.name;

    final titleText = _mode == AiComposerMode.create
        ? (isSkill ? 'Create Skill with AI' : 'Create Persona with AI')
        : 'Enhance ${targetName ?? (isSkill ? 'Skill' : 'Persona')}';

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: DraggableScrollableSheet(
        initialChildSize: 0.86,
        minChildSize: 0.5,
        maxChildSize: 0.96,
        expand: false,
        builder: (ctx, scrollController) => Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.withOpacity(0.4),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor:
                        theme.colorScheme.primary.withOpacity(0.14),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      color: theme.colorScheme.primary,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          titleText,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16.5,
                          ),
                        ),
                        Text(
                          _mode == AiComposerMode.create
                              ? 'Catalog-aware generation with duplicate check & reuse'
                              : 'Creates an isolated draft copy you can test before switching',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Colors.grey,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                controller: scrollController,
                padding: const EdgeInsets.all(16),
                children: [
                  if (!widget.aiService.isConfigured)
                    Container(
                      margin: const EdgeInsets.only(bottom: 14),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.orange.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                        border:
                            Border.all(color: Colors.orange.withOpacity(0.4)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.key_off_rounded, color: Colors.orange),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'No API key configured. Open Settings from the home menu to add your API key before generating with AI.',
                              style: TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ],
                      ),
                    ),

                  // Input Section
                  TextField(
                    controller: _promptController,
                    maxLines: 3,
                    enabled: !_isGenerating,
                    decoration: InputDecoration(
                      labelText: _mode == AiComposerMode.create
                          ? (isSkill
                              ? 'Describe the skill workflow'
                              : 'Describe the agent persona & role')
                          : 'Optional enhancement instructions (leave blank for Auto-Audit)',
                      hintText: _mode == AiComposerMode.create
                          ? (isSkill
                              ? 'e.g. Open Uber, enter destination {place}, confirm fare, and book'
                              : 'e.g. A safe travel assistant that manages maps and WhatsApp updates')
                          : 'e.g. Parameterize contact name and add a confirmation step',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _quickChips.map((chip) {
                      return ActionChip(
                        avatar: const Icon(Icons.bolt_rounded, size: 14),
                        label: Text(chip, style: const TextStyle(fontSize: 11)),
                        onPressed: _isGenerating
                            ? null
                            : () => setState(() => _promptController.text = chip),
                      );
                    }).toList(),
                  ),

                  if (_mode == AiComposerMode.enhance) ...[
                    const SizedBox(height: 8),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Include recent failed task traces',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      subtitle: const Text(
                        'Helps the LLM spot where previous runs stalled',
                        style: TextStyle(fontSize: 11),
                      ),
                      value: _includeRecentFailures,
                      onChanged: _isGenerating
                          ? null
                          : (val) =>
                              setState(() => _includeRecentFailures = val),
                    ),
                  ],

                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: (_isGenerating || !widget.aiService.isConfigured)
                        ? null
                        : _generateInitial,
                    icon: _isGenerating
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Icon(_mode == AiComposerMode.enhance &&
                                _promptController.text.trim().isEmpty
                            ? Icons.fact_check_rounded
                            : Icons.auto_awesome_rounded),
                    label: Text(
                      _isGenerating
                          ? 'Composing with AI...'
                          : (_mode == AiComposerMode.create
                              ? 'Generate Draft'
                              : (_promptController.text.trim().isEmpty
                                  ? 'Run Auto-Audit & Enhance'
                                  : 'Generate Enhanced Copy')),
                    ),
                  ),

                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline_rounded,
                              color: Colors.redAccent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _error!,
                              style: const TextStyle(
                                color: Colors.redAccent,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (_hasDraft) ...[
                    const Divider(height: 28),
                    _buildDuplicateWarnings(theme),
                    _buildDraftPreview(theme),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _refineController,
                            enabled: !_isGenerating,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: 'Follow-up refinement',
                              hintText: 'e.g. Make step 3 ask confirmation',
                              border: OutlineInputBorder(),
                            ),
                            onSubmitted: (_) => _refineDraft(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          onPressed: _isGenerating ? null : _refineDraft,
                          icon: const Icon(Icons.send_rounded, size: 16),
                          label: const Text('Refine'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            if (_hasDraft)
              Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  border: Border(
                    top: BorderSide(color: Colors.grey.withOpacity(0.2)),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _isGenerating
                            ? null
                            : () => _finishWithSelection(
                                  openEvaluator: false,
                                  openManualEditor: true,
                                ),
                        icon: const Icon(Icons.edit_rounded, size: 16),
                        label: Text(
                          widget.returnResultDirectly
                              ? 'Apply to Editor'
                              : 'Open in Editor',
                        ),
                      ),
                    ),
                    if (!widget.returnResultDirectly) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _isGenerating
                              ? null
                              : () => _finishWithSelection(
                                    openEvaluator: true,
                                    openManualEditor: false,
                                  ),
                          icon: const Icon(Icons.science_rounded, size: 16),
                          label: const Text('Test & Evaluate'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDuplicateWarnings(ThemeData theme) {
    final warnings = _skillResult?.duplicateWarnings ??
        _personaResult?.duplicateWarnings ??
        const <DuplicateWarning>[];
    if (warnings.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.withOpacity(0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.amber.withOpacity(0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.content_copy_rounded, size: 18, color: Colors.amber),
              SizedBox(width: 8),
              Text(
                'Similar Item Already Exists',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ...warnings.map((w) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${w.existingName} (${w.existingId}): ${w.reason}',
                      style: const TextStyle(fontSize: 12),
                    ),
                    if (!widget.returnResultDirectly) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () => Navigator.pop(
                              context,
                              AiComposerOutcome(reuseExistingId: w.existingId),
                            ),
                            icon: const Icon(Icons.check_circle_outline, size: 15),
                            label: const Text('Reuse Existing'),
                          ),
                          FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: () {
                              if (w.entityType == 'skill') {
                                final target =
                                    _skillService.getSkillById(w.existingId);
                                if (target != null) {
                                  setState(() {
                                    _mode = AiComposerMode.enhance;
                                    _enhanceSkillTarget = target;
                                    _skillResult = null;
                                  });
                                  _generateInitial();
                                }
                              } else {
                                final target = _personaService
                                    .getPersonaById(w.existingId);
                                if (target != null) {
                                  setState(() {
                                    _mode = AiComposerMode.enhance;
                                    _enhancePersonaTarget = target;
                                    _personaResult = null;
                                  });
                                  _generateInitial();
                                }
                              }
                            },
                            icon: const Icon(Icons.auto_fix_high_rounded, size: 15),
                            label: const Text('Enhance Existing Instead'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              )),
        ],
      ),
    );
  }

  Widget _buildDraftPreview(ThemeData theme) {
    if (_skillResult != null) {
      final skill = _skillResult!.skill;
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      skill.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                  Chip(
                    label: Text(skill.category, style: const TextStyle(fontSize: 11)),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              Text(
                skill.description,
                style: const TextStyle(fontSize: 12.5, color: Colors.grey),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.lightbulb_outline_rounded,
                        size: 16, color: theme.colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _skillResult!.rationale,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              if (skill.parameters.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: skill.parameters
                      .map((p) => Chip(
                            label: Text('{${p.name}}',
                                style: const TextStyle(
                                    fontFamily: 'monospace', fontSize: 11)),
                            visualDensity: VisualDensity.compact,
                          ))
                      .toList(),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                'Recipe Steps (${skill.steps.length})',
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
              ),
              const SizedBox(height: 6),
              ...skill.steps.map((s) => Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${s.stepNumber}. ',
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 12)),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.instruction,
                                  style: const TextStyle(fontSize: 12)),
                              if (s.isComposableReference)
                                Text(
                                  'Reuses skill: ${s.referencedSkillId}',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (s.requiresConfirmation)
                          const Icon(Icons.shield_rounded,
                              size: 14, color: Colors.amber),
                      ],
                    ),
                  )),
            ],
          ),
        ),
      );
    }

    if (_personaResult != null) {
      final persona = _personaResult!.persona;
      final proposed = _personaResult!.proposedNewSkills;
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      persona.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                  if (persona.temperatureOverride != null)
                    Chip(
                      label: Text(
                        'Temp ${persona.temperatureOverride!.toStringAsFixed(1)}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              Text(
                persona.description,
                style: const TextStyle(fontSize: 12.5, color: Colors.grey),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _personaResult!.rationale,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'System Prompt Modifier:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
              const SizedBox(height: 4),
              Text(
                persona.systemPromptModifier,
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              Text(
                'Scoped Skills (${persona.assignedSkillIds.length}):',
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: persona.assignedSkillIds.map((id) {
                  final existing = _skillService.getSkillById(id);
                  return Chip(
                    label: Text(
                      existing?.name ?? id,
                      style: const TextStyle(fontSize: 11),
                    ),
                    visualDensity: VisualDensity.compact,
                  );
                }).toList(),
              ),
              if (proposed.isNotEmpty) ...[
                const Divider(height: 20),
                const Text(
                  'Proposed Missing Skills (opt-in to create):',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
                ...proposed.map((s) => CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: _selectedProposedSkillIds.contains(s.id),
                      title: Text(s.name,
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600)),
                      subtitle: Text(
                        '${s.steps.length} steps • ${s.description}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                      onChanged: (checked) {
                        setState(() {
                          if (checked == true) {
                            _selectedProposedSkillIds.add(s.id);
                          } else {
                            _selectedProposedSkillIds.remove(s.id);
                          }
                        });
                      },
                    )),
              ],
            ],
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }
}
