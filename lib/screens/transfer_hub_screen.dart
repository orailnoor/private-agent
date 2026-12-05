import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/custom_skill.dart';
import '../models/persona_memory.dart';
import '../models/transfer_bundle.dart';
import '../services/custom_skill_service.dart';
import '../services/persona_memory_service.dart';
import '../services/persona_service.dart';
import '../services/routine_service.dart';
import '../services/screen_automation_service.dart';
import '../services/transfer_bundle_service.dart';
import '../services/trigger_registry.dart';

class TransferHubScreen extends StatefulWidget {
  final int initialTabIndex;
  final Set<String> preselectedSkillIds;
  final Set<String> preselectedPersonaIds;
  final Set<String> preselectedRoutineIds;

  const TransferHubScreen({
    super.key,
    this.initialTabIndex = 0,
    this.preselectedSkillIds = const {},
    this.preselectedPersonaIds = const {},
    this.preselectedRoutineIds = const {},
  });

  @override
  State<TransferHubScreen> createState() => _TransferHubScreenState();
}

class _TransferHubScreenState extends State<TransferHubScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  final CustomSkillService _skillService = CustomSkillService();
  final PersonaService _personaService = PersonaService();
  final PersonaMemoryService _memoryService = PersonaMemoryService();
  final RoutineService _routineService = RoutineService();
  final ScreenAutomationService _screenService = ScreenAutomationService();
  final TransferBundleService _transferService = TransferBundleService();

  // Export state
  List<CustomSkill> _allSkills = [];
  List<AgentPersona> _allPersonas = [];
  List<AutonomousRoutine> _allRoutines = [];
  Map<String, PersonaMemoryState> _personaMemories = {};
  Set<String> _directSkillIds = {};
  Set<String> _directPersonaIds = {};
  Set<String> _directRoutineIds = {};
  bool _includeDependencies = true;
  bool _includePersonaMemory = true;
  final TextEditingController _exportSearchCtrl = TextEditingController();

  // Import state
  final TextEditingController _importJsonCtrl = TextEditingController();
  ImportReviewPlan? _importPlan;
  String? _importError;
  bool _isApplying = false;
  Set<TriggerPermissionType> _missingTriggerPerms = {};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex,
    );
    _loadCatalog();
  }

  Future<void> _loadCatalog() async {
    await _skillService.init();
    await _personaService.init();
    await _routineService.init();
    if (!mounted) return;

    final skills = _skillService.getAllSkills(includeDisabled: true);
    final personas = _personaService.getAllPersonas();
    final routines = _routineService.getAllRoutines();
    final memories = <String, PersonaMemoryState>{};
    for (final p in personas) {
      final mem = await _memoryService.loadMemory(p.id);
      if (!mem.isEmpty) {
        memories[p.id] = mem;
      }
    }
    if (!mounted) return;

    final hasPreselection = widget.preselectedSkillIds.isNotEmpty ||
        widget.preselectedPersonaIds.isNotEmpty ||
        widget.preselectedRoutineIds.isNotEmpty;

    setState(() {
      _allSkills = skills;
      _allPersonas = personas;
      _allRoutines = routines;
      _personaMemories = memories;
      if (hasPreselection) {
        _directSkillIds = Set.from(widget.preselectedSkillIds);
        _directPersonaIds = Set.from(widget.preselectedPersonaIds);
        _directRoutineIds = Set.from(widget.preselectedRoutineIds);
      } else {
        // Default to Full Backup
        _directSkillIds = skills.map((s) => s.id).toSet();
        _directPersonaIds = personas.map((p) => p.id).toSet();
        _directRoutineIds = routines.map((r) => r.id).toSet();
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _exportSearchCtrl.dispose();
    _importJsonCtrl.dispose();
    super.dispose();
  }

  DependencyResolutionResult get _resolvedExport =>
      _transferService.resolveExportDependencies(
        directSkillIds: _directSkillIds,
        directPersonaIds: _directPersonaIds,
        directRoutineIds: _directRoutineIds,
        includeDependencies: _includeDependencies,
      );

  void _selectExportPreset(String preset) {
    setState(() {
      switch (preset) {
        case 'all':
          _directSkillIds = _allSkills.map((s) => s.id).toSet();
          _directPersonaIds = _allPersonas.map((p) => p.id).toSet();
          _directRoutineIds = _allRoutines.map((r) => r.id).toSet();
          break;
        case 'personas':
          _directSkillIds = {};
          _directPersonaIds = _allPersonas.map((p) => p.id).toSet();
          _directRoutineIds = {};
          break;
        case 'skills':
          _directSkillIds = _allSkills.map((s) => s.id).toSet();
          _directPersonaIds = {};
          _directRoutineIds = {};
          break;
        case 'routines':
          _directSkillIds = {};
          _directPersonaIds = {};
          _directRoutineIds = _allRoutines.map((r) => r.id).toSet();
          break;
        case 'clear':
          _directSkillIds = {};
          _directPersonaIds = {};
          _directRoutineIds = {};
          break;
      }
    });
  }

  Future<void> _exportToDownloads(DependencyResolutionResult resolved) async {
    final bundle = await _transferService.buildBundleAsync(
      resolved,
      includePersonaMemories: _includePersonaMemory,
    );
    final jsonStr = bundle.toPrettyJson();
    final filename =
        'privateagent_bundle_${DateTime.now().millisecondsSinceEpoch}.json';
    final path = await _screenService.saveJsonFileToDownloads(filename, jsonStr);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          path != null
              ? 'Exported bundle to $path'
              : 'Failed to save bundle to Downloads',
        ),
      ),
    );
  }

  Future<void> _shareBundle(DependencyResolutionResult resolved) async {
    try {
      final bundle = await _transferService.buildBundleAsync(
        resolved,
        includePersonaMemories: _includePersonaMemory,
      );
      final jsonStr = bundle.toPrettyJson();
      final filename =
          'privateagent_bundle_${DateTime.now().millisecondsSinceEpoch}.json';
      final tempDir = await getTemporaryDirectory();
      final tempFile = File('${tempDir.path}/$filename');
      await tempFile.writeAsString(jsonStr);
      await Share.shareXFiles(
        [XFile(tempFile.path, mimeType: 'application/json')],
        text:
            'PrivateAgent Bundle (${bundle.personas.length} personas, ${bundle.skills.length} skills, ${bundle.routines.length} routines)',
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Share failed: $e')),
        );
      }
    }
  }

  Future<void> _copyBundleJson(DependencyResolutionResult resolved) async {
    final bundle = await _transferService.buildBundleAsync(
      resolved,
      includePersonaMemories: _includePersonaMemory,
    );
    Clipboard.setData(ClipboardData(text: bundle.toPrettyJson()));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Bundle JSON copied to clipboard!')),
    );
  }

  Future<void> _showRawJsonPreview(DependencyResolutionResult resolved) async {
    final bundle = await _transferService.buildBundleAsync(
      resolved,
      includePersonaMemories: _includePersonaMemory,
    );
    if (!mounted) return;
    final jsonStr = bundle.toPrettyJson();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bundle JSON Preview'),
        content: SizedBox(
          width: double.maxFinite,
          height: 360,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                jsonStr,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickImportFile() async {
    final content = await _screenService.pickJsonFile();
    if (content == null || content.trim().isEmpty) return;
    _importJsonCtrl.text = content;
    _analyzeImportText(content);
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.trim().isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Clipboard is empty.')),
      );
      return;
    }
    _importJsonCtrl.text = text;
    _analyzeImportText(text);
  }

  void _analyzeImportText(String rawJson) {
    try {
      final plan = _transferService.analyzeBundleJson(rawJson);
      setState(() {
        _importPlan = plan;
        _importError = null;
        _missingTriggerPerms = {};
      });
      _refreshMissingTriggerPermissions(plan);
    } catch (e) {
      setState(() {
        _importPlan = null;
        _importError = e.toString().replaceFirst('FormatException: ', '');
        _missingTriggerPerms = {};
      });
    }
  }

  Future<void> _refreshMissingTriggerPermissions(ImportReviewPlan plan) async {
    final needed = <TriggerPermissionType>{};
    for (final review in plan.routineReviews) {
      if (!review.willBeApplied || !review.item.isEnabled) continue;
      needed.addAll(TriggerRegistry().requiredPermissionsForRoutine(review.item));
    }
    if (needed.isEmpty) {
      if (mounted) setState(() => _missingTriggerPerms = {});
      return;
    }

    final statuses = await _screenService.checkTriggerPermissions(needed);
    final missing = needed.where((p) => statuses[p] != true).toSet();
    if (mounted) {
      setState(() => _missingTriggerPerms = missing);
    }
  }

  Future<void> _grantTriggerPermission(TriggerPermissionType perm) async {
    await _screenService.requestTriggerPermission(perm);
    if (_importPlan != null) {
      await _refreshMissingTriggerPermissions(_importPlan!);
    }
  }

  void _includeAvailableDependencies(List<ImportMissingDependency> missing) {
    final plan = _importPlan;
    if (plan == null) return;
    setState(() {
      for (final dep in missing) {
        if (!dep.availableInBundle) continue;
        if (dep.missingType == 'skill') {
          for (final r in plan.skillReviews) {
            if (r.id == dep.missingId) {
              r.isSelected = true;
              if (r.hasConflict && r.conflictAction == ImportConflictAction.skip) {
                r.conflictAction = ImportConflictAction.clone;
              }
            }
          }
        } else if (dep.missingType == 'persona') {
          for (final r in plan.personaReviews) {
            if (r.id == dep.missingId) {
              r.isSelected = true;
              if (r.hasConflict && r.conflictAction == ImportConflictAction.skip) {
                r.conflictAction = ImportConflictAction.clone;
              }
            }
          }
        }
      }
    });
  }

  Future<void> _applyImport() async {
    final plan = _importPlan;
    if (plan == null || plan.selectedToImportCount == 0) return;

    setState(() => _isApplying = true);
    try {
      final result = await _transferService.applyImportPlan(plan);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Imported ${result.addedCount} new, ${result.overwrittenCount} overwritten, ${result.clonedCount} cloned (${result.skippedCount} skipped).',
          ),
          backgroundColor: Colors.green,
        ),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _importError = 'Import failed: $e');
      }
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Import / Export Hub',
            style: TextStyle(fontWeight: FontWeight.bold)),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.upload_file_rounded), text: 'Export Bundle'),
            Tab(icon: Icon(Icons.download_for_offline_rounded), text: 'Import Bundle'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildExportTab(),
          _buildImportTab(),
        ],
      ),
    );
  }

  Widget _buildExportTab() {
    final theme = Theme.of(context);
    final resolved = _resolvedExport;
    final bundle = _transferService.buildBundle(
      resolved,
      personaMemories: _includePersonaMemory ? _personaMemories : const {},
    );
    final query = _exportSearchCtrl.text.trim().toLowerCase();

    final filteredPersonas = _allPersonas
        .where((p) =>
            query.isEmpty ||
            p.name.toLowerCase().contains(query) ||
            p.description.toLowerCase().contains(query))
        .toList();
    final filteredSkills = _allSkills
        .where((s) =>
            query.isEmpty ||
            s.name.toLowerCase().contains(query) ||
            s.category.toLowerCase().contains(query))
        .toList();
    final filteredRoutines = _allRoutines
        .where((r) =>
            query.isEmpty ||
            r.name.toLowerCase().contains(query) ||
            r.description.toLowerCase().contains(query))
        .toList();

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Quick Presets
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _presetChip('Full Backup', 'all'),
                    _presetChip('Personas', 'personas'),
                    _presetChip('Skills', 'skills'),
                    _presetChip('Routines', 'routines'),
                    _presetChip('Clear', 'clear'),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Auto-Include Linked Dependencies',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                ),
                subtitle: const Text(
                  'Includes Personas, assigned Skills, and sub-skills needed by selected items',
                  style: TextStyle(fontSize: 11.5),
                ),
                value: _includeDependencies,
                onChanged: (val) => setState(() => _includeDependencies = val),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Include Persona Memory',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                ),
                subtitle: const Text(
                  'Replicates learned facts, contact profiles, and episodes (turn off to share clean templates)',
                  style: TextStyle(fontSize: 11.5),
                ),
                value: _includePersonaMemory,
                onChanged: (val) => setState(() => _includePersonaMemory = val),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _exportSearchCtrl,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  hintText: 'Filter personas, skills, or routines...',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Personas Section
              _buildExportGroup<AgentPersona>(
                title: 'Agent Personas',
                icon: Icons.psychology_rounded,
                items: filteredPersonas,
                selectedIds: resolved.finalPersonaIds,
                allSelected: _allPersonas.isNotEmpty &&
                    _directPersonaIds.length == _allPersonas.length,
                onToggleAll: (select) {
                  setState(() {
                    if (select) {
                      _directPersonaIds = _allPersonas.map((p) => p.id).toSet();
                    } else {
                      _directPersonaIds.clear();
                    }
                  });
                },
                itemId: (p) => p.id,
                itemTitle: (p) => p.name,
                itemSubtitle: (p) {
                  final mem = _personaMemories[p.id];
                  final memSuffix = _includePersonaMemory &&
                          mem != null &&
                          !mem.isEmpty
                      ? ' • ${mem.summaryCountsLabel}'
                      : '';
                  return '${p.assignedSkillIds.length} scoped skills$memSuffix';
                },
                requiredBy: (p) => resolved.personaRequiredBy[p.id],
                onChanged: (p, checked) {
                  setState(() {
                    if (checked) {
                      _directPersonaIds.add(p.id);
                    } else {
                      _directPersonaIds.remove(p.id);
                    }
                  });
                },
              ),

              const SizedBox(height: 10),
              // Skills Section
              _buildExportGroup<CustomSkill>(
                title: 'Skills Library',
                icon: Icons.auto_stories_rounded,
                items: filteredSkills,
                selectedIds: resolved.finalSkillIds,
                allSelected: _allSkills.isNotEmpty &&
                    _directSkillIds.length == _allSkills.length,
                onToggleAll: (select) {
                  setState(() {
                    if (select) {
                      _directSkillIds = _allSkills.map((s) => s.id).toSet();
                    } else {
                      _directSkillIds.clear();
                    }
                  });
                },
                itemId: (s) => s.id,
                itemTitle: (s) => s.name,
                itemSubtitle: (s) => '${s.category} • ${s.steps.length} steps',
                requiredBy: (s) => resolved.skillRequiredBy[s.id],
                onChanged: (s, checked) {
                  setState(() {
                    if (checked) {
                      _directSkillIds.add(s.id);
                    } else {
                      _directSkillIds.remove(s.id);
                    }
                  });
                },
              ),

              const SizedBox(height: 10),
              // Routines Section
              _buildExportGroup<AutonomousRoutine>(
                title: 'Autonomous Routines',
                icon: Icons.repeat_rounded,
                items: filteredRoutines,
                selectedIds: resolved.finalRoutineIds,
                allSelected: _allRoutines.isNotEmpty &&
                    _directRoutineIds.length == _allRoutines.length,
                onToggleAll: (select) {
                  setState(() {
                    if (select) {
                      _directRoutineIds = _allRoutines.map((r) => r.id).toSet();
                    } else {
                      _directRoutineIds.clear();
                    }
                  });
                },
                itemId: (r) => r.id,
                itemTitle: (r) => r.name,
                itemSubtitle: (r) =>
                    'Persona: ${r.personaId} • ${TriggerRegistry().summarizeRoutineTriggers(r)}',
                requiredBy: (_) => null,
                onChanged: (r, checked) {
                  setState(() {
                    if (checked) {
                      _directRoutineIds.add(r.id);
                    } else {
                      _directRoutineIds.remove(r.id);
                    }
                  });
                },
              ),
            ],
          ),
        ),

        // Sticky Export Action Bar
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(top: BorderSide(color: Colors.grey.withOpacity(0.2))),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${bundle.personas.length} Personas • ${bundle.skills.length} Skills • ${bundle.routines.length} Routines'
                      '${bundle.personaMemories.isNotEmpty ? ' • ${bundle.personaMemories.length} Memory Store${bundle.personaMemories.length == 1 ? '' : 's'}' : ''}',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: bundle.totalItems == 0
                        ? null
                        : () => _showRawJsonPreview(resolved),
                    icon: const Icon(Icons.data_object_rounded, size: 16),
                    label: const Text('View JSON', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: bundle.totalItems == 0
                          ? null
                          : () => _exportToDownloads(resolved),
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Save File'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: bundle.totalItems == 0
                        ? null
                        : () => _shareBundle(resolved),
                    icon: const Icon(Icons.share_rounded, size: 16),
                    label: const Text('Share'),
                  ),
                  const SizedBox(width: 8),
                  IconButton.outlined(
                    tooltip: 'Copy JSON',
                    onPressed: bundle.totalItems == 0
                        ? null
                        : () => _copyBundleJson(resolved),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _presetChip(String label, String key) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ActionChip(
        label: Text(label, style: const TextStyle(fontSize: 11.5)),
        onPressed: () => _selectExportPreset(key),
      ),
    );
  }

  Widget _buildExportGroup<T>({
    required String title,
    required IconData icon,
    required List<T> items,
    required Set<String> selectedIds,
    required bool allSelected,
    required void Function(bool) onToggleAll,
    required String Function(T) itemId,
    required String Function(T) itemTitle,
    required String Function(T) itemSubtitle,
    required Set<String>? Function(T) requiredBy,
    required void Function(T, bool) onChanged,
  }) {
    final selectedInGroup =
        items.where((item) => selectedIds.contains(itemId(item))).length;

    return Card(
      margin: EdgeInsets.zero,
      child: ExpansionTile(
        initiallyExpanded: true,
        leading: Icon(icon, size: 20),
        title: Text(
          '$title ($selectedInGroup/${items.length})',
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
        ),
        trailing: TextButton(
          onPressed: items.isEmpty ? null : () => onToggleAll(!allSelected),
          child: Text(allSelected ? 'None' : 'All',
              style: const TextStyle(fontSize: 12)),
        ),
        children: items.isEmpty
            ? [
                const Padding(
                  padding: EdgeInsets.all(14),
                  child: Text('No items match filter.',
                      style: TextStyle(color: Colors.grey, fontSize: 12)),
                ),
              ]
            : items.map((item) {
                final id = itemId(item);
                final isChecked = selectedIds.contains(id);
                final reqNames = requiredBy(item);
                final isDependencyOnly =
                    reqNames != null && reqNames.isNotEmpty;

                return CheckboxListTile(
                  dense: true,
                  value: isChecked,
                  title: Text(
                    itemTitle(item),
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(itemSubtitle(item),
                          style: const TextStyle(fontSize: 11.5)),
                      if (isDependencyOnly)
                        Text(
                          'Required by: ${reqNames.join(', ')}',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: Theme.of(context).colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                  onChanged: (val) => onChanged(item, val ?? false),
                );
              }).toList(),
      ),
    );
  }

  Widget _buildImportTab() {
    final theme = Theme.of(context);
    final plan = _importPlan;
    final missingDeps = plan != null
        ? _transferService.findMissingDependencies(plan)
        : const <ImportMissingDependency>[];

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // Source selection
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Load PrivateAgent Bundle (.json)',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _pickImportFile,
                              icon: const Icon(Icons.folder_open_rounded,
                                  size: 18),
                              label: const Text('Pick File'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _pasteFromClipboard,
                              icon: const Icon(Icons.content_paste_rounded,
                                  size: 18),
                              label: const Text('Paste Clipboard'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _importJsonCtrl,
                        maxLines: 4,
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 11.5),
                        decoration: const InputDecoration(
                          hintText:
                              'Paste privateagent_bundle_v1 JSON payload here...',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonalIcon(
                          onPressed: () =>
                              _analyzeImportText(_importJsonCtrl.text),
                          icon: const Icon(Icons.fact_check_rounded, size: 16),
                          label: const Text('Review Bundle'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              if (_importError != null) ...[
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
                        child: Text(_importError!,
                            style: const TextStyle(
                                color: Colors.redAccent, fontSize: 12.5)),
                      ),
                    ],
                  ),
                ),
              ],

              if (plan != null) ...[
                const SizedBox(height: 16),
                // Bulk actions
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Review & Selective Overwrite',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 14.5),
                      ),
                    ),
                    Text(
                      '${plan.selectedToImportCount} to apply',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ActionChip(
                      label: const Text('Import New Only',
                          style: TextStyle(fontSize: 11)),
                      onPressed: () => setState(() => plan.selectNewOnly()),
                    ),
                    ActionChip(
                      label: const Text('Overwrite All Conflicts',
                          style: TextStyle(fontSize: 11)),
                      onPressed: () => setState(() => plan
                          .applyBulkConflictAction(ImportConflictAction.overwrite)),
                    ),
                    ActionChip(
                      label: const Text('Clone All Conflicts',
                          style: TextStyle(fontSize: 11)),
                      onPressed: () => setState(() => plan
                          .applyBulkConflictAction(ImportConflictAction.clone)),
                    ),
                  ],
                ),

                if (plan.bundle.personaMemories.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Replace Local Memory on Overwrite',
                      style: TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    subtitle: Text(
                      plan.overwriteReplacesMemory
                          ? 'Exact state replication: replaces local memory with bundle memory when overwriting a persona'
                          : 'Merge mode: combines imported facts, contacts & episodes into existing local memory',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    value: plan.overwriteReplacesMemory,
                    onChanged: (val) =>
                        setState(() => plan.overwriteReplacesMemory = val),
                  ),
                ],

                if (missingDeps.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.amber.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(12),
                      border:
                          Border.all(color: Colors.amber.withOpacity(0.45)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.warning_amber_rounded,
                                color: Colors.amber, size: 18),
                            SizedBox(width: 8),
                            Text(
                              'Missing Linked Dependencies',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ...missingDeps.take(4).map((d) => Text(
                              '• ${d.consumerName} references missing ${d.missingType} "${d.missingId}"',
                              style: const TextStyle(fontSize: 11.5),
                            )),
                        if (missingDeps.any((d) => d.availableInBundle)) ...[
                          const SizedBox(height: 8),
                          FilledButton.tonalIcon(
                            onPressed: () =>
                                _includeAvailableDependencies(missingDeps),
                            icon: const Icon(Icons.playlist_add_check_rounded,
                                size: 16),
                            label:
                                const Text('Include Available Dependencies'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],

                if (_missingTriggerPerms.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.blueAccent.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border:
                          Border.all(color: Colors.blueAccent.withOpacity(0.4)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Imported Routine Trigger Permissions Needed',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: _missingTriggerPerms.map((perm) {
                            return ActionChip(
                              avatar: const Icon(Icons.security_rounded, size: 14),
                              label: Text('Grant ${perm.displayName}',
                                  style: const TextStyle(fontSize: 11)),
                              onPressed: () => _grantTriggerPermission(perm),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),
                if (plan.skillReviews.isNotEmpty)
                  _buildReviewSection('Skills (${plan.skillReviews.length})',
                      plan.skillReviews),
                if (plan.personaReviews.isNotEmpty)
                  _buildReviewSection(
                      'Personas (${plan.personaReviews.length})',
                      plan.personaReviews),
                if (plan.routineReviews.isNotEmpty)
                  _buildReviewSection(
                      'Routines (${plan.routineReviews.length})',
                      plan.routineReviews),
              ],
            ],
          ),
        ),

        if (plan != null)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              border:
                  Border(top: BorderSide(color: Colors.grey.withOpacity(0.2))),
            ),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: (_isApplying || plan.selectedToImportCount == 0)
                    ? null
                    : _applyImport,
                icon: _isApplying
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.check_rounded),
                label: Text(
                  _isApplying
                      ? 'Applying Bundle...'
                      : 'Apply Import (${plan.selectedToImportCount} items)',
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildReviewSection<T>(
    String heading,
    List<ImportItemReview<T>> reviews,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            heading,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
          ),
        ),
        ...reviews.map((review) {
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Checkbox(
                        value: review.isSelected,
                        onChanged: (val) {
                          setState(() {
                            review.isSelected = val ?? false;
                            if (!review.isSelected && review.hasConflict) {
                              review.conflictAction = ImportConflictAction.skip;
                            } else if (review.isSelected &&
                                review.hasConflict &&
                                review.conflictAction ==
                                    ImportConflictAction.skip) {
                              review.conflictAction =
                                  ImportConflictAction.clone;
                            }
                          });
                        },
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              review.title,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 13.5),
                            ),
                            Text(
                              review.subtitle,
                              style: const TextStyle(
                                  fontSize: 11.5, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: (review.hasConflict
                                  ? Colors.amber
                                  : Colors.green)
                              .withOpacity(0.16),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          review.hasConflict
                              ? 'CONFLICT (${review.conflictReason})'
                              : 'NEW',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: review.hasConflict
                                ? Colors.amber.shade800
                                : Colors.green,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (review.hasConflict) ...[
                    if (review.isActiveOrCritical)
                      Padding(
                        padding: const EdgeInsets.only(left: 12, bottom: 6),
                        child: Text(
                          'Currently active/enabled locally — overwriting updates live behavior immediately.',
                          style: TextStyle(
                              fontSize: 11, color: Colors.orange.shade700),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(left: 12),
                      child: SegmentedButton<ImportConflictAction>(
                        segments: const [
                          ButtonSegment(
                            value: ImportConflictAction.overwrite,
                            label: Text('Overwrite', style: TextStyle(fontSize: 11)),
                          ),
                          ButtonSegment(
                            value: ImportConflictAction.clone,
                            label: Text('Clone', style: TextStyle(fontSize: 11)),
                          ),
                          ButtonSegment(
                            value: ImportConflictAction.skip,
                            label: Text('Skip', style: TextStyle(fontSize: 11)),
                          ),
                        ],
                        selected: {review.conflictAction},
                        onSelectionChanged: (set) {
                          final choice = set.first;
                          setState(() {
                            review.conflictAction = choice;
                            review.isSelected =
                                choice != ImportConflictAction.skip;
                          });
                        },
                      ),
                    ),
                    if (review.diffLines.isNotEmpty)
                      ExpansionTile(
                        tilePadding: const EdgeInsets.only(left: 12, right: 4),
                        title: const Text('Compare Changes',
                            style: TextStyle(fontSize: 12)),
                        children: review.diffLines
                            .map((line) => Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                      16, 0, 12, 6),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text('• $line',
                                        style: const TextStyle(fontSize: 11.5)),
                                  ),
                                ))
                            .toList(),
                      ),
                  ],
                ],
              ),
            ),
          );
        }),
      ],
    );
  }
}
