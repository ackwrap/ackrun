part of 'ai_workbench_page.dart';

Map<String, String> get _resourceKinds => {
  'mcp': strings.aiResourceServer,
  'skill': strings.aiResourceSkill,
  'instruction': strings.aiResourceInstruction,
  'rule': strings.aiResourceRule,
  'agent': strings.aiResourceAgent,
};

String _resourceMessage(Object error) => switch (error) {
  ApiException(code: 'AI_RESOURCE_CHANGED' || 'AI_PROJECT_CHANGED') =>
    strings.aiResourceChanged,
  ApiException(code: 'AI_RESOURCE_ASSIGNED') => strings.aiResourceInUse,
  ApiException(code: 'AI_DUPLICATE') => strings.aiResourceDuplicate,
  ApiException(code: 'AI_INVALID') => strings.aiResourceInvalid,
  AiClientConflictException() ||
  FormatException() => strings.aiResourceConflict,
  _ => strings.aiResourceError,
};

_Row _resourceRef(_Row item) => {
  'id': item['id'],
  'revision': item['revision'],
};

extension _WorkbenchResources on _AiWorkbenchPageState {
  Future<_Row> _resourcePreview(_Row body) async {
    final call = widget.call;
    if (call == null) throw ApiException(strings.aiUnavailable);
    return _Row.from(
      await call(ManagementRoute.postAiPreview, body: body) as Map,
    );
  }

  Future<void> _loadResources() async {
    final generation = ++_resourceGeneration;
    _updateState(() {
      _resourceLoading = true;
      _resourceError = null;
    });
    try {
      final data = await _resourcePreview({'action': 'resource_list'});
      if (!mounted || generation != _resourceGeneration) return;
      if (data['resources'] is! List) {
        throw ApiException(strings.aiResourceError);
      }
      _updateState(() => _resources = _rows(data['resources']));
    } catch (e) {
      if (mounted && generation == _resourceGeneration) {
        _updateState(() => _resourceError = _resourceMessage(e));
      }
    } finally {
      if (mounted && generation == _resourceGeneration) {
        _updateState(() => _resourceLoading = false);
      }
    }
  }

  Future<void> _resourceAction(Future<String?> Function() act) async {
    if (_busy || _resourceLoading) return;
    _updateState(() {
      _resourceNotice = null;
      _resourceError = null;
    });
    try {
      final notice = await act();
      if (!mounted || notice == null) return;
      _updateState(() => _resourceNotice = notice);
      await _loadResources();
    } catch (e) {
      if (mounted) _updateState(() => _resourceError = _resourceMessage(e));
    }
  }

  Future<AiLocalSkill?> _chooseSkill() async {
    final project = _resourceProject;
    if (_resourceScope.isNotEmpty && project == null) {
      throw ApiException('', code: 'AI_PROJECT_CHANGED');
    }
    final skills = await _integrator.localSkills(
      directory: project?['directory'],
      projectClient: project?['client'],
    );
    if (!mounted || _tab != _Tab.resources) return null;
    return showDialog<AiLocalSkill>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(strings.aiResourceDiscover),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(strings.aiResourceDiscoverHint),
              if (skills.isEmpty)
                Text(strings.aiResourceEmpty)
              else
                Flexible(
                  child: SizedBox(
                    width: 560,
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: skills.length,
                      itemBuilder: (context, index) {
                        final skill = skills[index];
                        return ListTile(
                          key: ValueKey('ai-resource-local-$index'),
                          title: Text(
                            '${skill.name} · ${skill.client.displayName}',
                          ),
                          subtitle: Text(skill.file.path),
                          onTap: () => Navigator.pop(d, skill),
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(strings.cancel),
          ),
        ],
      ),
    );
  }

  Future<void> _resourceEditor({
    _Row? item,
    bool importSkill = false,
    bool discover = false,
  }) => _resourceAction(() async {
    _Row data = {};
    if (discover) {
      final skill = await _chooseSkill();
      if (!mounted || skill == null) return null;
      data = await _resourcePreview({
        'action': 'resource_skill_import',
        'sample': skill.read(),
      });
    } else if (importSkill) {
      final selected = await FilePicker.pickFile(
        dialogTitle: strings.aiResourceImport,
        type: FileType.custom,
        allowedExtensions: ['md'],
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      );
      if (!mounted || selected == null) return null;
      if (selected.uri.scheme != 'file') {
        throw ApiException('', code: 'AI_INVALID');
      }
      final file = File.fromUri(selected.uri);
      if (file.uri.pathSegments.last.toUpperCase() != 'SKILL.MD' ||
          await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() > 48 << 10) {
        throw ApiException('', code: 'AI_INVALID');
      }
      final sample = await file.readAsString();
      if (!mounted) return null;
      data = await _resourcePreview({
        'action': 'resource_skill_import',
        'sample': sample,
      });
    } else if (item != null) {
      data = await _resourcePreview({
        'action': 'resource_read',
        'resource': _resourceRef(item),
      });
    }
    if (!mounted || _tab != _Tab.resources) return null;
    final resource = _Row.from(
      data['resource'] as Map? ??
          {'kind': _resourceKind == '' ? 'mcp' : _resourceKind},
    );
    if ((item != null || importSkill || discover) && data['resource'] == null) {
      throw ApiException(strings.aiResourceError);
    }
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ResourceEditor(
        resource: resource,
        imported: importSkill || discover,
        previous: data['previous'] as Map?,
        save: (draft) async {
          if (!mounted) throw ApiException(strings.aiUnavailable);
          await _edit({'action': 'resource_save', 'resource': draft});
          if (mounted) {
            _updateState(() {
              _resourceKind = draft['kind'];
              _resourceQuery = '';
              _resourceSearchGeneration++;
            });
          }
        },
      ),
    );
    return saved == true ? strings.aiResourceSaved : null;
  });

  Future<void> _deleteResource(_Row item) => _resourceAction(() async {
    if (_rows(item['bindings']).isNotEmpty) {
      throw ApiException('', code: 'AI_RESOURCE_ASSIGNED');
    }
    final remove = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text("${strings.aiRemove} · ${item['name']}"),
        content: Text(strings.aiResourceConfirmRemove),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(strings.cancel),
          ),
          FilledButton(
            key: const ValueKey('ai-resource-delete-confirm'),
            onPressed: () => Navigator.pop(d, true),
            child: Text(strings.aiRemove),
          ),
        ],
      ),
    );
    if (!mounted || remove != true) return null;
    await _edit({'action': 'resource_remove', 'resource': _resourceRef(item)});
    return strings.aiResourceRemoved;
  });

  _Row? get _resourceProject => _allProjects
      .where(
        (p) => p['id'] == _resourceScope && p['environment'] == _environment,
      )
      .firstOrNull;

  Future<void> _assignResource(_Row item) => _resourceAction(() async {
    final project = _resourceProject;
    final env = _environment;
    final integrator = _integrator;
    final scope = _resourceScope;
    if (scope.isNotEmpty && project == null) {
      throw ApiException('', code: 'AI_PROJECT_CHANGED');
    }
    final ref = _resourceRef(item);
    final data = await _resourcePreview({
      'action': 'resource_read',
      'resource': ref,
    });
    if (!mounted ||
        _tab != _Tab.resources ||
        scope != _resourceScope ||
        env != _environment) {
      return null;
    }
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ResourceAssignment(
        item: item,
        environment: env,
        scope: project == null
            ? _environmentLabel
            : "$_environmentLabel · ${project['name']}",
        project: project,
        integrator: integrator,
        outputs: _Row.from(data['outputs'] as Map),
        commit: (changes) async {
          if (!mounted || _environment != env || _resourceScope != scope) {
            throw ApiException('', code: 'AI_PROJECT_CHANGED');
          }
          await _edit({
            'action': 'resource_assign',
            'resource': ref,
            'resource_env': env,
            if (project != null) 'project': _resourceRef(project),
            'resource_changes': changes,
          });
        },
      ),
    );
    if (result != null && mounted) {
      unawaited(_refreshCliStatuses());
      return result;
    }
    return null;
  });

  Widget _resourceSection() {
    final disabled = _busy || _resourceLoading;
    final scopeProjects = _allProjects.where(
      (p) => p['environment'] == _environment,
    );
    final missing = _resourceScope.isNotEmpty && _resourceProject == null;
    final filtered = _resources
        .where(
          (r) =>
              (_resourceKind.isEmpty || r['kind'] == _resourceKind) &&
              (r['name'] as String).toLowerCase().contains(
                _resourceQuery.trim().toLowerCase(),
              ),
        )
        .toList();
    return AdvancedToolSection(
      title: strings.aiResources,
      description: strings.aiResourcesHint,
      actions: [
        AckwrapActionButton(
          size: AckwrapButtonSize.field,
          key: const ValueKey('ai-resource-discover'),
          label: strings.aiResourceDiscover,
          icon: Icons.folder_open_outlined,
          onPressed: disabled || missing
              ? null
              : () => _resourceEditor(discover: true),
        ),
        AckwrapActionButton(
          size: AckwrapButtonSize.field,
          key: const ValueKey('ai-resource-import'),
          label: strings.aiResourceImport,
          icon: Icons.file_open_outlined,
          onPressed: disabled ? null : () => _resourceEditor(importSkill: true),
        ),
        AckwrapActionButton(
          size: AckwrapButtonSize.field,
          key: const ValueKey('ai-resource-add'),
          label: strings.aiResourceAdd,
          icon: Icons.add,
          variant: AckwrapButtonVariant.primary,
          onPressed: disabled ? null : () => _resourceEditor(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          LayoutBuilder(
            builder: (context, box) {
              final width = box.maxWidth < 570
                  ? box.maxWidth
                  : ((box.maxWidth - 12) / 2).clamp(0.0, 320.0);
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  SizedBox(
                    width: width,
                    child: _aiSelect(
                      key: ValueKey('ai-resource-scope-$_resourceScope'),
                      label: strings.aiResourceScope,
                      value: _resourceScope,
                      items: [
                        DropdownMenuItem(
                          value: '',
                          child: Text(
                            strings.aiResourceGlobal,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        for (final p in scopeProjects)
                          DropdownMenuItem(
                            value: p['id'] as String,
                            child: Text(
                              "${p['name']} · ${p['client']}",
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        if (missing)
                          DropdownMenuItem(
                            value: _resourceScope,
                            child: Text(strings.aiSessionRemoved),
                          ),
                      ],
                      onChanged: disabled
                          ? null
                          : (v) => _updateState(() {
                              _resourceScope = v ?? '';
                              _resourceNotice = null;
                            }),
                    ),
                  ),
                  SizedBox(
                    width: width,
                    child: AckwrapField(
                      label: strings.search,
                      child: TextFormField(
                        key: ValueKey(
                          'ai-resource-search-$_resourceSearchGeneration',
                        ),
                        initialValue: _resourceQuery,
                        onChanged: (s) =>
                            _updateState(() => _resourceQuery = s),
                        style: Theme.of(context).textTheme.bodySmall,
                        decoration: InputDecoration(
                          contentPadding: _aiFieldPadding,
                          hintText: strings.aiResourceSearch,
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 17,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _tag(context, _environmentLabel, active: true),
                      if (widget.clientPlatform.supportsWsl)
                        AckwrapActionButton(
                          size: AckwrapButtonSize.field,
                          variant: AckwrapButtonVariant.ghost,
                          label: strings.aiResourceEnvironment,
                          icon: Icons.swap_horiz_rounded,
                          onPressed: disabled ? null : () => _go(_Tab.clients),
                        ),
                      if (widget.onOpenMcpSettings != null &&
                          (_resourceKind.isEmpty || _resourceKind == 'mcp'))
                        AckwrapActionButton(
                          key: const ValueKey('ai-resource-mcp-settings'),
                          size: AckwrapButtonSize.field,
                          variant: AckwrapButtonVariant.ghost,
                          label: strings.aiResourceMcpSettings,
                          icon: Icons.tune_rounded,
                          onPressed: disabled ? null : widget.onOpenMcpSettings,
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final k in {
                '': strings.aiResourceAll,
                ..._resourceKinds,
              }.entries)
                AckwrapChoice(
                  key: ValueKey('ai-resource-filter-${k.key}'),
                  label: k.value,
                  selected: _resourceKind == k.key,
                  minimumHeight: 30,
                  onPressed: () => _updateState(() => _resourceKind = k.key),
                ),
            ],
          ),
          if (_resourceLoading) const LinearProgressIndicator(),
          if (_resourceError != null)
            AckwrapNotice(message: _resourceError!, isError: true),
          if (missing)
            AckwrapNotice(message: strings.aiResourceNoScope, isError: true),
          if (_resourceNotice != null) AckwrapNotice(message: _resourceNotice!),
          if (filtered.isEmpty && !_resourceLoading && _resourceError == null)
            Text(strings.aiResourceEmpty),
          for (final r in filtered) _resourceCard(r, disabled, missing),
        ],
      ),
    );
  }

  Widget _resourceCard(_Row item, bool disabled, bool missing) {
    final bindings = _rows(item['bindings']);
    final clients = List<String>.from(item['clients'] ?? []);
    final id = item['id'];
    final assigned = bindings.where(
      (b) =>
          b['environment'] == _environment &&
          (b['project_id'] ?? '') == _resourceScope,
    );
    final t = AckwrapTokens.of(context);
    return Container(
      key: ValueKey('ai-resource-row-$id'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: t.line),
        borderRadius: BorderRadius.circular(t.radiusMedium),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 9,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                item['name'],
                style: Theme.of(context).textTheme.titleMedium,
              ),
              _tag(context, _resourceKinds[item['kind']] ?? '—'),
              Text("v${item['version']}"),
              if (assigned.isEmpty) Text(strings.aiResourceUnassigned),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(strings.aiResourceApplies),
              for (final c in AiCliClient.values)
                if (clients.contains(c.id) &&
                    (_resourceProject == null ||
                        c.id == _resourceProject?['client']))
                  _tag(
                    context,
                    c.displayName,
                    active: assigned.any((b) => b['client'] == c.id),
                  ),
            ],
          ),
          if (bindings.isNotEmpty)
            Text(
              "${strings.aiResourceAssigned} · ${bindings.map((b) {
                final p = _allProjects.where((p) => p['id'] == b['project_id']).firstOrNull;
                return [b['environment'], if (p != null) p['name'], b['client'], if (b['version'] != item['version']) strings.aiResourcePending].join(' / ');
              }).join('  ·  ')}",
            ),
          if (_resourceProject != null &&
              !clients.contains(_resourceProject?['client']))
            Text(strings.aiResourceUnavailable),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AckwrapActionButton(
                key: ValueKey('ai-resource-assign-$id'),
                label: strings.aiResourceAssign,
                icon: Icons.tune,
                onPressed:
                    disabled ||
                        missing ||
                        (_resourceProject != null &&
                            !clients.contains(_resourceProject?['client']))
                    ? null
                    : () => _assignResource(item),
              ),
              AckwrapActionButton(
                key: ValueKey('ai-resource-edit-$id'),
                label: strings.aiEdit,
                icon: Icons.edit_outlined,
                onPressed: disabled ? null : () => _resourceEditor(item: item),
              ),
              TextButton(
                key: ValueKey('ai-resource-delete-$id'),
                onPressed: disabled ? null : () => _deleteResource(item),
                child: Text(strings.aiRemove),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ResourceAssignment extends StatefulWidget {
  const _ResourceAssignment({
    required this.item,
    required this.environment,
    required this.scope,
    required this.project,
    required this.integrator,
    required this.outputs,
    required this.commit,
  });
  final _Row item, outputs;
  final String environment, scope;
  final _Row? project;
  final AiClientIntegrator integrator;
  final Future<void> Function(List<Map<String, Object?>> changes) commit;
  @override
  State<_ResourceAssignment> createState() => _ResourceAssignmentState();
}

class _ResourceAssignmentState extends State<_ResourceAssignment> {
  late final bindings = {
    for (final b in _rows(widget.item['bindings']))
      if (b['environment'] == widget.environment &&
          (b['project_id'] ?? '') == (widget.project?['id'] ?? ''))
        b['client'] as String: b,
  };
  late final selected = bindings.keys.toSet();
  List<AiResourcePlan>? plans;
  String? error;
  bool busy = false;

  void preview() {
    final result = <AiResourcePlan>[];
    final item = widget.item;
    for (final c in AiCliClient.values) {
      final binding = bindings[c.id];
      final enable = selected.contains(c.id);
      if (binding == null && !enable) continue;
      try {
        if (enable && widget.outputs[c.id] is! String) {
          throw const FormatException();
        }
        final plan = widget.integrator.previewResource(
          client: c,
          kind: item['kind'],
          name: item['name'],
          output: enable ? widget.outputs[c.id] as String : null,
          binding: binding,
          directory: widget.project?['directory'] as String?,
        );
        if (!enable ||
            binding == null ||
            binding['version'] != item['version'] ||
            plan.before != plan.after) {
          result.add(plan);
        }
      } catch (e) {
        if (binding != null &&
            !enable &&
            (e is AiClientConflictException ||
                e is FormatException ||
                e is FileSystemException)) {
          result.add(
            widget.integrator.keepEditedResource(
              client: c,
              kind: item['kind'],
              name: item['name'],
              directory: widget.project?['directory'] as String?,
            ),
          );
          continue;
        }
        setState(
          () => error = '${c.displayName} · ${strings.aiResourceConflict}',
        );
        return;
      }
    }
    setState(() {
      error = result.isEmpty ? strings.aiResourceNoChanges : null;
      if (result.isNotEmpty) plans = result;
    });
  }

  Future<void> apply() async {
    final confirmed = plans;
    if (confirmed == null || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.integrator.applyResources(
        confirmed,
        commitWorkspace: () =>
            widget.commit([for (final p in confirmed) p.change]),
      );
      if (mounted) {
        Navigator.pop(
          context,
          confirmed.any((p) => p.keepLocalFile)
              ? strings.aiResourceKept
              : strings.aiResourceApplied,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = _resourceMessage(e);
          plans = null;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selection = plans == null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text("${strings.aiResourceAssign} · ${widget.item['name']}"),
        scrollable: true,
        content: SizedBox(
          width: 610,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Text(
                widget.scope,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (widget.project != null)
                SelectableText(widget.project!['directory']),
              Text(strings.aiResourceSelection),
              if (['instruction', 'skill'].contains(widget.item['kind']))
                Text(
                  strings.aiResourceShared,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (selection)
                for (final c in AiCliClient.values)
                  if (widget.project == null ||
                      widget.project!['client'] == c.id)
                    CheckboxListTile(
                      key: ValueKey('ai-resource-client-${c.id}'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(c.displayName),
                      value: selected.contains(c.id),
                      subtitle: !widget.outputs.containsKey(c.id)
                          ? Text(strings.aiResourceUnavailable)
                          : bindings[c.id] == null
                          ? null
                          : Text(
                              bindings[c.id]!['version'] ==
                                      widget.item['version']
                                  ? strings.aiResourceAssigned
                                  : strings.aiResourcePending,
                            ),
                      onChanged: !widget.outputs.containsKey(c.id)
                          ? null
                          : (v) => setState(() {
                              error = null;
                              if (v == true) {
                                selected.add(c.id);
                              } else {
                                selected.remove(c.id);
                              }
                            }),
                    ),
              for (final plan in plans ?? const <AiResourcePlan>[]) ...[
                const Divider(),
                Text(
                  plan.client.displayName,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                SelectableText(plan.path),
                if (plan.before != null) ...[
                  Text(strings.aiResourceBefore),
                  SelectableText(plan.before!),
                ],
                if (plan.keepLocalFile)
                  AckwrapNotice(
                    message: strings.aiResourceKeepFile,
                    isError: true,
                  )
                else if (plan.after == null)
                  Text(strings.aiResourceWithdraw)
                else ...[
                  Text(strings.aiResourceAfter),
                  SelectableText(plan.after!),
                ],
              ],
              if (error != null)
                AckwrapNotice(
                  message: error!,
                  isError: error != strings.aiResourceNoChanges,
                ),
              if (busy) const LinearProgressIndicator(),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(strings.cancel),
          ),
          if (!selection)
            TextButton(
              onPressed: busy ? null : () => setState(() => plans = null),
              child: Text(strings.aiResourceBack),
            ),
          if (selection)
            FilledButton(
              key: const ValueKey('ai-resource-preview'),
              onPressed: preview,
              child: Text(strings.aiResourcePreview),
            )
          else
            FilledButton(
              key: const ValueKey('ai-resource-confirm'),
              onPressed: busy ? null : apply,
              child: Text(strings.aiResourceApply),
            ),
        ],
      ),
    );
  }
}
