import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/agent_persona.dart';
import '../models/custom_skill.dart';
import '../services/ai_service.dart';
import '../services/custom_skill_service.dart';
import '../services/persona_service.dart';
import '../widgets/ai_composer_sheet.dart';
import '../widgets/compact_hub_ui.dart';
import 'persona_memory_screen.dart';

class PersonaEditorScreen extends StatefulWidget {
  final AgentPersona? personaToEdit;
  final AiService? aiService;

  const PersonaEditorScreen({
    super.key,
    this.personaToEdit,
    this.aiService,
  });

  @override
  State<PersonaEditorScreen> createState() => _PersonaEditorScreenState();
}

class _PersonaEditorScreenState extends State<PersonaEditorScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _formKey = GlobalKey<FormState>();
  final PersonaService _personaService = PersonaService();
  final CustomSkillService _skillService = CustomSkillService();
  late final AiService _aiService;

  late TextEditingController _nameController;
  late TextEditingController _descController;
  late TextEditingController _promptController;
  late TextEditingController _jsonController;
  late TextEditingController _skillSearchController;

  String _selectedAvatar = 'smart_toy';
  List<String> _assignedSkillIds = [];
  bool _isDefault = false;
  double _temperature = 1.0;
  bool _memoryEnabled = true;
  int _maxPromptChars = 2400;
  int _maxCoreFacts = 25;
  int _maxEntityProfiles = 60;
  int _maxEpisodes = 30;
  int _condenseThreshold = 15;
  String? _jsonError;
  String _skillCategoryFilter = 'All';

  List<CustomSkill> _allSkills = [];

  final List<Map<String, dynamic>> _avatarOptions = [
    {'key': 'smart_toy', 'label': 'AI Agent', 'icon': Icons.smart_toy_rounded},
    {
      'key': 'chat',
      'label': 'Chat',
      'icon': Icons.chat_bubble_outline_rounded,
    },
    {
      'key': 'settings_suggest',
      'label': 'Operator',
      'icon': Icons.settings_suggest_rounded,
    },
    {
      'key': 'play_circle_filled',
      'label': 'Media',
      'icon': Icons.play_circle_fill_rounded,
    },
    {
      'key': 'account_balance',
      'label': 'Finance',
      'icon': Icons.account_balance_rounded,
    },
    {
      'key': 'shopping_cart',
      'label': 'Shop',
      'icon': Icons.shopping_cart_rounded,
    },
    {'key': 'work', 'label': 'Work', 'icon': Icons.work_rounded},
    {'key': 'star', 'label': 'Star', 'icon': Icons.star_rounded},
  ];

  final List<Map<String, String>> _behaviorTemplates = [
    {
      'title': 'General Assistant',
      'prompt':
          'You are an all-around Android automation assistant. Maintain clear and helpful reasoning.',
    },
    {
      'title': 'Strict Operator',
      'prompt':
          'You are a high-speed device operator. Execute native actions concisely with minimal conversation.',
    },
    {
      'title': 'Cautious & Safe',
      'prompt':
          'Prioritize user safety. Always require explicit confirmation before sending messages or altering settings.',
    },
    {
      'title': 'Media Specialist',
      'prompt':
          'Specialized in video playback, music streaming, and entertainment navigation.',
    },
  ];

  @override
  void initState() {
    super.initState();
    _aiService = widget.aiService ?? AiService();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(_handleTabChange);

    final p = widget.personaToEdit;
    _nameController = TextEditingController(text: p?.name ?? '');
    _descController = TextEditingController(text: p?.description ?? '');
    _promptController =
        TextEditingController(text: p?.systemPromptModifier ?? '');
    _selectedAvatar = p?.avatarIcon ?? 'smart_toy';
    _assignedSkillIds = p != null ? List.from(p.assignedSkillIds) : [];
    _isDefault = p?.isDefault ?? false;
    _temperature = p?.temperatureOverride ?? 1.0;
    final memCfg = p?.memoryConfig ?? const PersonaMemoryConfig();
    _memoryEnabled = memCfg.enabled;
    _maxPromptChars = memCfg.maxPromptChars;
    _maxCoreFacts = memCfg.maxCoreFacts;
    _maxEntityProfiles = memCfg.maxEntityProfiles;
    _maxEpisodes = memCfg.maxEpisodes;
    _condenseThreshold = memCfg.condenseThreshold;

    _jsonController = TextEditingController();
    _skillSearchController = TextEditingController();

    _loadSkills();
    _syncVisualToJson();
  }

  Future<void> _loadSkills() async {
    if (!_aiService.isConfigured) {
      await _aiService.init();
    }
    await _skillService.init();
    if (!mounted) return;
    setState(() {
      _allSkills = _skillService.getAllSkills(includeDisabled: true);
      if (widget.personaToEdit == null && _assignedSkillIds.isEmpty) {
        _assignedSkillIds = _allSkills.map((s) => s.id).toList();
      }
    });
  }

  Future<void> _openAiAssist() async {
    final current = _buildPersonaFromForm();
    final hasMeaningfulDraft = _nameController.text.trim().isNotEmpty ||
        _promptController.text.trim().isNotEmpty;

    final outcome = await AiComposerSheet.show(
      context,
      entityType: AiComposerEntityType.persona,
      mode: hasMeaningfulDraft
          ? AiComposerMode.enhance
          : AiComposerMode.create,
      aiService: _aiService,
      targetPersona: hasMeaningfulDraft ? current : null,
      returnResultDirectly: true,
    );
    if (outcome?.persona == null || !mounted) return;

    for (final newSkill in outcome!.proposedNewSkills) {
      await _skillService.saveSkill(newSkill);
    }
    await _loadSkills();
    if (!mounted) return;
    final generated = outcome.persona!;
    setState(() {
      _nameController.text = generated.name;
      _descController.text = generated.description;
      _promptController.text = generated.systemPromptModifier;
      _selectedAvatar = generated.avatarIcon;
      _assignedSkillIds = List.from(generated.assignedSkillIds);
      _temperature = generated.temperatureOverride ?? 1.0;
      _syncVisualToJson();
    });
  }

  @override
  void dispose() {
    _tabController.removeListener(_handleTabChange);
    _tabController.dispose();
    _nameController.dispose();
    _descController.dispose();
    _promptController.dispose();
    _jsonController.dispose();
    _skillSearchController.dispose();
    super.dispose();
  }

  void _handleTabChange() {
    if (_tabController.indexIsChanging) return;
    if (_tabController.index == 1) {
      _syncVisualToJson();
    } else {
      _syncJsonToVisual();
    }
  }

  AgentPersona _buildPersonaFromForm() {
    return AgentPersona(
      id: widget.personaToEdit?.id ??
          'persona_${DateTime.now().millisecondsSinceEpoch}',
      name: _nameController.text.trim().isEmpty
          ? 'New Agent Persona'
          : _nameController.text.trim(),
      description: _descController.text.trim(),
      avatarIcon: _selectedAvatar,
      systemPromptModifier: _promptController.text.trim(),
      assignedSkillIds: _assignedSkillIds,
      isDefault: _isDefault,
      temperatureOverride: _temperature,
      draftOfPersonaId: widget.personaToEdit?.draftOfPersonaId,
      enhancementRationale: widget.personaToEdit?.enhancementRationale,
      previousVersionSnapshot: widget.personaToEdit?.previousVersionSnapshot,
      memoryConfig: PersonaMemoryConfig(
        enabled: _memoryEnabled,
        maxPromptChars: _maxPromptChars,
        maxCoreFacts: _maxCoreFacts,
        maxEntityProfiles: _maxEntityProfiles,
        maxEpisodes: _maxEpisodes,
        condenseThreshold: _condenseThreshold,
      ),
    );
  }

  void _syncVisualToJson() {
    final persona = _buildPersonaFromForm();
    const encoder = JsonEncoder.withIndent('  ');
    _jsonController.text = encoder.convert(persona.toJson());
    setState(() {
      _jsonError = null;
    });
  }

  bool _syncJsonToVisual() {
    final raw = _jsonController.text.trim();
    if (raw.isEmpty) return true;

    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final parsed = AgentPersona.fromJson(decoded);

      setState(() {
        _nameController.text = parsed.name;
        _descController.text = parsed.description;
        _promptController.text = parsed.systemPromptModifier;
        _selectedAvatar = parsed.avatarIcon;
        _assignedSkillIds = List.from(parsed.assignedSkillIds);
        _isDefault = parsed.isDefault;
        _temperature = parsed.temperatureOverride ?? 1.0;
        _memoryEnabled = parsed.memoryConfig.enabled;
        _maxPromptChars = parsed.memoryConfig.maxPromptChars;
        _maxCoreFacts = parsed.memoryConfig.maxCoreFacts;
        _maxEntityProfiles = parsed.memoryConfig.maxEntityProfiles;
        _maxEpisodes = parsed.memoryConfig.maxEpisodes;
        _condenseThreshold = parsed.memoryConfig.condenseThreshold;
        _jsonError = null;
      });
      return true;
    } catch (e) {
      setState(() {
        _jsonError = 'Invalid JSON: $e';
      });
      return false;
    }
  }

  Future<void> _savePersona() async {
    if (_tabController.index == 1) {
      final success = _syncJsonToVisual();
      if (!success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text(_jsonError ?? 'Please fix JSON errors before saving.'),
            backgroundColor: Colors.redAccent,
          ),
        );
        return;
      }
    } else {
      if (!_formKey.currentState!.validate()) return;
    }

    final persona = _buildPersonaFromForm();
    if (persona.isDraft) {
      await _personaService.saveDraft(persona);
    } else {
      await _personaService.savePersona(persona);
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Persona "${persona.name}" saved successfully!'),
          backgroundColor: Colors.indigoAccent,
        ),
      );
      Navigator.pop(context, true);
    }
  }

  IconData _getIconData(String key) {
    for (final opt in _avatarOptions) {
      if (opt['key'] == key) return opt['icon'] as IconData;
    }
    return Icons.smart_toy_rounded;
  }

  Future<void> _showAvatarPickerDialog() async {
    final palette = HubPalette.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose Avatar', style: TextStyle(fontSize: 16)),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _avatarOptions.map((opt) {
              final key = opt['key'] as String;
              final isSelected = _selectedAvatar == key;
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  setState(() => _selectedAvatar = key);
                  Navigator.pop(ctx);
                },
                child: Container(
                  width: 74,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    color: isSelected ? palette.accentBg : palette.surfaceInset,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isSelected
                          ? palette.borderActive
                          : palette.borderSubtle,
                      width: isSelected ? 1.5 : 1,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        opt['icon'] as IconData,
                        size: 22,
                        color: isSelected
                            ? palette.accentFg
                            : palette.textSecondary,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        opt['label'] as String,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
                          color: isSelected
                              ? palette.accentFg
                              : palette.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 50,
        centerTitle: false,
        title: Text(
          widget.personaToEdit == null ? 'Create Persona' : 'Edit Persona',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 16.5,
            color: palette.textPrimary,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.auto_awesome_rounded, color: palette.accentFg),
            tooltip: 'AI Assist',
            onPressed: _openAiAssist,
          ),
          AppBarActionPill(
            icon: Icons.check_rounded,
            label: 'Save',
            tooltip: 'Save Persona',
            onPressed: _savePersona,
          ),
          const SizedBox(width: 8),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(40),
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
              labelStyle:
                  const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              tabs: const [
                Tab(
                  height: 38,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.tune_rounded, size: 15),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text('Visual', overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ),
                Tab(
                  height: 38,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.data_object_rounded, size: 15),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text('JSON', overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildVisualTab(),
          _buildJsonTab(),
        ],
      ),
    );
  }

  Widget _buildVisualTab() {
    final palette = HubPalette.of(context);
    final filteredSkills = _allSkills.where((s) {
      final matchesCat = _skillCategoryFilter == 'All' ||
          s.category == _skillCategoryFilter;
      final query = _skillSearchController.text.toLowerCase().trim();
      final matchesQuery = query.isEmpty ||
          s.name.toLowerCase().contains(query) ||
          s.description.toLowerCase().contains(query);
      return matchesCat && matchesQuery;
    }).toList();

    final categories = ['All', ...{for (var s in _allSkills) s.category}];

    final identityCard = CompactSectionCard(
      title: 'Persona Identity',
      icon: Icons.badge_outlined,
      collapsible: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: _showAvatarPickerDialog,
                borderRadius: BorderRadius.circular(14),
                child: Tooltip(
                  message: 'Change Avatar',
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: palette.accentBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: palette.borderActive.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Icon(
                          _getIconData(_selectedAvatar),
                          color: palette.accentFg,
                          size: 22,
                        ),
                        Positioned(
                          right: 2,
                          bottom: 2,
                          child: Icon(
                            Icons.edit_rounded,
                            size: 10,
                            color: palette.accentFg,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: _nameController,
                  style: TextStyle(fontSize: 13.5, color: palette.textPrimary),
                  decoration: palette.inputDecoration(
                    labelText: 'Persona Name *',
                    hintText: 'e.g. Work Productivity Specialist',
                  ),
                  validator: (val) => val == null || val.trim().isEmpty
                      ? 'Name is required'
                      : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _descController,
            maxLines: 2,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Role Overview / Summary',
              hintText: 'e.g. Handles emails, slack chats, and calendar tasks',
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: palette.surfaceInset,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.borderSubtle),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Default Persona',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                      Text(
                        'Fallback when launching PrivateAgent',
                        style: TextStyle(
                          fontSize: 11,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: 30,
                  child: Switch(
                    value: _isDefault,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: (val) => setState(() => _isDefault = val),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    final behaviorCard = CompactSectionCard(
      title: 'Behavioral Prompt',
      icon: Icons.psychology_outlined,
      collapsible: false,
      trailing: PopupMenuButton<String>(
        tooltip: 'Apply Style Preset',
        onSelected: (prompt) => setState(() => _promptController.text = prompt),
        itemBuilder: (ctx) => _behaviorTemplates
            .map(
              (t) => PopupMenuItem<String>(
                value: t['prompt']!,
                child: Text(t['title']!, style: const TextStyle(fontSize: 13)),
              ),
            )
            .toList(),
        child: MicroMetaPill(
          icon: Icons.auto_awesome_rounded,
          label: 'Presets ▾',
          fg: palette.accentFg,
          bg: palette.accentBg,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            controller: _promptController,
            maxLines: 4,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Custom System Instructions',
              hintText:
                  'e.g. Prioritize communication accuracy and verify recipients.',
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.thermostat_rounded,
                  size: 16, color: palette.textSecondary),
              const SizedBox(width: 6),
              Text(
                'Creativity',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.textSecondary,
                ),
              ),
              Expanded(
                child: Slider(
                  value: _temperature,
                  min: 0.0,
                  max: 1.5,
                  divisions: 15,
                  label: _temperature.toStringAsFixed(1),
                  onChanged: (val) => setState(() => _temperature = val),
                ),
              ),
              MicroMetaPill(
                label: _temperature.toStringAsFixed(1),
                fg: palette.infoFg,
                bg: palette.infoBg,
              ),
            ],
          ),
        ],
      ),
    );

    final scopedSkillsCard = CompactSectionCard(
      title: 'Scoped Skills',
      icon: Icons.lock_outline_rounded,
      collapsible: true,
      initiallyExpanded: false,
      expandOnWideTablet: true,
      summary: '${_assignedSkillIds.length} / ${_allSkills.length} assigned',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _skillSearchController,
                  onChanged: (_) => setState(() {}),
                  style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
                  decoration: palette.inputDecoration(
                    hintText: 'Filter skills...',
                    prefixIcon: Icon(Icons.search_rounded,
                        size: 17, color: palette.textSecondary),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 7),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: palette.accentFg,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () {
                  setState(() {
                    if (_assignedSkillIds.length == _allSkills.length) {
                      _assignedSkillIds.clear();
                    } else {
                      _assignedSkillIds = _allSkills.map((s) => s.id).toList();
                    }
                  });
                },
                child: Text(
                  _assignedSkillIds.length == _allSkills.length
                      ? 'Clear All'
                      : 'Select All',
                  style: const TextStyle(
                      fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: categories.map((cat) {
                final isSelected = _skillCategoryFilter == cat;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => setState(() => _skillCategoryFilter = cat),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? palette.filledPrimaryBg
                            : palette.surfaceInset,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isSelected
                              ? palette.filledPrimaryBg
                              : palette.borderSubtle,
                        ),
                      ),
                      child: Text(
                        cat,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight:
                              isSelected ? FontWeight.w700 : FontWeight.w500,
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
          ),
          const SizedBox(height: 8),
          if (filteredSkills.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: Text(
                  'No skills match your filter.',
                  style: TextStyle(fontSize: 12, color: palette.textSecondary),
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: filteredSkills.length,
                separatorBuilder: (_, __) => const SizedBox(height: 4),
                itemBuilder: (context, idx) {
                  final skill = filteredSkills[idx];
                  final isAssigned = _assignedSkillIds.contains(skill.id);
                  return InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: () {
                      setState(() {
                        if (isAssigned) {
                          _assignedSkillIds.remove(skill.id);
                        } else {
                          _assignedSkillIds.add(skill.id);
                        }
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      decoration: BoxDecoration(
                        color: isAssigned
                            ? palette.accentBg
                            : palette.surfaceInset,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: isAssigned
                              ? palette.borderActive.withValues(alpha: 0.45)
                              : palette.borderSubtle,
                        ),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 22,
                            height: 22,
                            child: Checkbox(
                              value: isAssigned,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              onChanged: (checked) {
                                setState(() {
                                  if (checked == true) {
                                    if (!_assignedSkillIds.contains(skill.id)) {
                                      _assignedSkillIds.add(skill.id);
                                    }
                                  } else {
                                    _assignedSkillIds.remove(skill.id);
                                  }
                                });
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  skill.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: palette.textPrimary,
                                  ),
                                ),
                                Text(
                                  '${skill.category} · ${skill.steps.length} steps',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );

    final memoryCard = CompactSectionCard(
      title: 'Memory & Guardrails',
      icon: Icons.memory_rounded,
      collapsible: true,
      initiallyExpanded: false,
      expandOnWideTablet: true,
      summary: _memoryEnabled
          ? 'Enabled · $_maxPromptChars chars · $_maxCoreFacts facts'
          : 'Memory disabled',
      trailing: widget.personaToEdit != null && !widget.personaToEdit!.isDraft
          ? TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: palette.accentFg,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => PersonaMemoryScreen(
                      persona: _buildPersonaFromForm(),
                      aiService: _aiService,
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.visibility_outlined, size: 15),
              label: const Text('Inspect', style: TextStyle(fontSize: 11.5)),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: palette.surfaceInset,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.borderSubtle),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Enable Stateful Memory',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                      Text(
                        'Retains facts, contact profiles, and episodes',
                        style: TextStyle(
                          fontSize: 11,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: 30,
                  child: Switch(
                    value: _memoryEnabled,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: (val) => setState(() => _memoryEnabled = val),
                  ),
                ),
              ],
            ),
          ),
          if (_memoryEnabled) ...[
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final twoCols = constraints.maxWidth >= 300;
                final fields = [
                  CompactStepperField(
                    label: 'Prompt Injection Cap',
                    value: _maxPromptChars,
                    min: 600,
                    max: 6000,
                    step: 200,
                    suffix: 'c',
                    onChanged: (v) => setState(() => _maxPromptChars = v),
                  ),
                  CompactStepperField(
                    label: 'Auto-Condense',
                    value: _condenseThreshold,
                    min: 5,
                    max: 40,
                    step: 5,
                    suffix: ' ep',
                    onChanged: (v) => setState(() => _condenseThreshold = v),
                  ),
                  CompactStepperField(
                    label: 'Max Core Facts',
                    value: _maxCoreFacts,
                    min: 10,
                    max: 60,
                    step: 5,
                    onChanged: (v) => setState(() => _maxCoreFacts = v),
                  ),
                  CompactStepperField(
                    label: 'Max Profiles',
                    value: _maxEntityProfiles,
                    min: 15,
                    max: 150,
                    step: 15,
                    onChanged: (v) => setState(() => _maxEntityProfiles = v),
                  ),
                  CompactStepperField(
                    label: 'Max Episodes',
                    value: _maxEpisodes,
                    min: 10,
                    max: 80,
                    step: 5,
                    onChanged: (v) => setState(() => _maxEpisodes = v),
                  ),
                ];

                if (!twoCols) {
                  return Column(
                    children: [
                      for (var i = 0; i < fields.length; i++) ...[
                        if (i > 0) const SizedBox(height: 8),
                        fields[i],
                      ],
                    ],
                  );
                }

                final rows = <Widget>[];
                for (var i = 0; i < fields.length; i += 2) {
                  if (i > 0) rows.add(const SizedBox(height: 8));
                  rows.add(
                    Row(
                      children: [
                        Expanded(child: fields[i]),
                        const SizedBox(width: 8),
                        if (i + 1 < fields.length)
                          Expanded(child: fields[i + 1])
                        else
                          const Expanded(child: SizedBox.shrink()),
                      ],
                    ),
                  );
                }
                return Column(children: rows);
              },
            ),
          ],
        ],
      ),
    );

    return Form(
      key: _formKey,
      child: ResponsiveTwoColumnEditor(
        leftChildren: [identityCard, behaviorCard],
        rightChildren: [scopedSkillsCard, memoryCard],
      ),
    );
  }

  Widget _buildJsonTab() {
    final palette = HubPalette.of(context);
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: palette.surfaceHeader,
            border: Border(bottom: BorderSide(color: palette.borderSubtle)),
          ),
          child: Row(
            children: [
              Icon(Icons.code_rounded, size: 17, color: palette.accentFg),
              const SizedBox(width: 8),
              Text(
                'Persona JSON Schema',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: palette.textPrimary,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                icon: const Icon(Icons.format_align_left_rounded, size: 15),
                label: const Text('Format', style: TextStyle(fontSize: 12)),
                onPressed: () {
                  try {
                    final obj = jsonDecode(_jsonController.text);
                    const encoder = JsonEncoder.withIndent('  ');
                    _jsonController.text = encoder.convert(obj);
                    setState(() => _jsonError = null);
                  } catch (e) {
                    setState(() => _jsonError = 'Format error: $e');
                  }
                },
              ),
              IconButton(
                icon: Icon(Icons.copy_rounded,
                    size: 17, color: palette.textSecondary),
                tooltip: 'Copy JSON',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _jsonController.text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text('Persona JSON copied to clipboard!')),
                  );
                },
              ),
            ],
          ),
        ),
        if (_jsonError != null)
          Container(
            padding: const EdgeInsets.all(10),
            color: palette.dangerBg,
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded,
                    color: palette.dangerFg, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _jsonError!,
                    style: TextStyle(
                      color: palette.dangerFg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _jsonController,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
                height: 1.4,
                color: palette.textPrimary,
              ),
              decoration: palette.inputDecoration(
                hintText: '{\n  "id": "...",\n  "name": "..."\n}',
              ),
            ),
          ),
        ),
      ],
    );
  }
}
