part of 'ai_workbench_page.dart';

String _projectError(Object e) => switch (e) {
  ApiException(code: 'AI_RESOURCE_ASSIGNED') => strings.aiResourceInUse,
  ApiException(code: 'AI_SESSION_UNAVAILABLE') => strings.aiSessionUnavailable,
  ApiException(code: 'AI_PROJECT_DUPLICATE') => strings.aiProjectDuplicate,
  ApiException(code: 'AI_PROJECT_CHANGED' || 'AI_CHANGED') =>
    strings.aiProjectChanged,
  ApiException(code: 'AI_INVALID') => strings.aiProjectInvalid,
  ApiException(code: 'AI_STOPPED') => strings.aiProjectConnect,
  _ => _accountError(e) ?? advancedToolError(e),
};

extension _AiClientProjects on _AiWorkbenchPageState {
  List<_Row> get _allProjects => _rows(workspaceSettings['projects']);

  String get _environmentLabel => _environment == 'native'
      ? (widget.clientPlatform.supportsWsl
            ? 'Windows'
            : strings.aiNativeEnvironment)
      : 'WSL · ${_environment.substring(4)}';

  Future<void> _openCliFolder(AiClientStatus status) async {
    try {
      await widget.clientPlatform.openConfigDirectory(status.configPath);
    } on Exception {
      if (mounted) AckwrapToastHost.show(context, strings.aiCliFolderFailed);
    }
  }

  Future<void> _showCliGuide(AiCliClient client) {
    final link = switch (client) {
      AiCliClient.codex => 'https://developers.openai.com/codex/cli/',
      AiCliClient.claudeCode => 'https://code.claude.com/docs/en/setup',
      AiCliClient.antigravity =>
        'https://antigravity.google/docs/getting-started/?tab=cli',
      AiCliClient.openCode => 'https://opencode.ai/docs/',
      AiCliClient.claudeDesktop => 'https://claude.ai/download',
      AiCliClient.cursorCli => 'https://docs.cursor.com/en/cli/overview',
      AiCliClient.copilotCli => 'https://docs.github.com/en/copilot/how-tos/use-copilot-agents/use-copilot-cli',
    };
    return _showAiDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('${client.displayName} · $_environmentLabel'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [Text(strings.aiCliGuideHint), SelectableText(link)],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(strings.aiClose),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(d);
              _copy(link, strings.aiCliGuideCopied);
            },
            child: Text(strings.copy),
          ),
        ],
      ),
    );
  }

  Future<void> _changeEnvironment({String? destination}) async {
    if (_busy || _launching != null || destination == _environment) return;
    _updateState(() {
      _busy = true;
      _environmentError = null;
    });
    try {
      if (destination == null) {
        final names = await widget.clientPlatform.distributions();
        if (!mounted) return;
        _updateState(() {
          _distributions = names;
          if (names.isEmpty) _environmentError = strings.aiWslEmpty;
        });
        return;
      }
      final selected = destination == 'native'
          ? null
          : await widget.clientPlatform.wslIntegrator(destination.substring(4));
      final integrator = selected ?? _nativeIntegrator;
      final (statuses, grok) = await integrator.inspectWorkbench(
        gatewayPort: _runningPort,
        native: selected == null,
      );
      if (!mounted) return;
      final checks = {
        for (final s in statuses)
          s.client: integrator.matchesManagedFiles(s.client),
      };
      _updateState(() {
        _cliRevision++;
        _wslIntegrator = selected;
        _environment = destination;
        _grok = grok;
        _resourceScope = '';
        _resourceNotice = null;
        _projectNotice = null;
        _setCliStatuses(statuses, checks);
      });
    } on Exception {
      if (mounted) {
        _updateState(() => _environmentError = strings.aiEnvironmentFailed);
      }
    } finally {
      if (mounted) {
        _updateState(() => _busy = false);
        if (_realtimePending) _queueLiveRefresh();
      }
    }
  }

  String _targetText(String source, String model) => source.isEmpty
      ? strings.aiProjectDefault
      : [_name(source), if (model.isNotEmpty) model].join(' / ');

  Widget _projectsSection() {
    final projects =
        _allProjects
            .where(
              (item) =>
                  (item['environment'] == _environment ||
                      item['pending'] == true) &&
                  _installedClients.any((c) => c.id == item['client']),
            )
            .toList()
          ..sort((a, b) {
            if (a['favorite'] != b['favorite']) {
              return a['favorite'] == true ? -1 : 1;
            }
            final recent = ((b['last_launch'] as num?) ?? 0).compareTo(
              (a['last_launch'] as num?) ?? 0,
            );
            return recent != 0
                ? recent
                : (a['name'] as String).compareTo(b['name'] as String);
          });
    final disabled = _busy || _launching != null;
    return AdvancedToolSection(
      title: strings.aiProjects,
      description: strings.aiProjectsHint,
      actions: [
        _aiAction(
          key: const ValueKey('ai-project-add'),
          label: strings.aiProjectAdd,
          icon: Icons.create_new_folder_outlined,
          variant: AckwrapButtonVariant.primary,
          onPressed: disabled || _installedClients.isEmpty
              ? null
              : () => _editProject(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                strings.aiClientEnvironment,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (widget.clientPlatform.supportsWsl) ...[
                for (final env in {
                  'native',
                  ..._distributions.map((name) => 'wsl:$name'),
                  _environment,
                })
                  AckwrapChoice(
                    key: ValueKey('ai-env-$env'),
                    selected: env == _environment,
                    minimumHeight: AckwrapTokens.of(context).fieldHeight,
                    label: env == 'native'
                        ? 'Windows'
                        : 'WSL · ${env.substring(4)}',
                    onPressed: disabled
                        ? null
                        : () => _changeEnvironment(destination: env),
                  ),
                _aiAction(
                  key: const ValueKey('ai-env-refresh'),
                  label: strings.aiWslRefresh,
                  icon: Icons.refresh,
                  onPressed: disabled ? null : () => _changeEnvironment(),
                ),
              ] else
                _tag(context, _environmentLabel),
            ],
          ),
          if (_distributions.isNotEmpty || _environment != 'native')
            Text(
              strings.aiWslHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (_environmentError != null)
            AckwrapNotice(message: _environmentError!, isError: true),
          if (_projectNotice != null)
            AckwrapNotice(message: _projectNotice!, isError: _projectFailed),
          if (projects.isEmpty) Text(strings.aiProjectEmpty),
          for (final p in projects) _projectRow(p, disabled),
        ],
      ),
    );
  }

  Widget _projectRow(_Row project, bool disabled) {
    final id = project['id'] as String;
    final client = AiCliClient.values
        .where((c) => c.id == project['client'])
        .firstOrNull;
    final favorite = project['favorite'] == true;
    final last = (project['last_launch'] as num?) ?? 0;
    final effort = project['reasoning_effort'] as String? ?? '';
    return Column(
      key: ValueKey('ai-project-row-$id'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        const Divider(),
        Row(
          children: [
            IconButton(
              key: ValueKey('ai-project-favorite-$id'),
              tooltip: strings.aiProjectFavorite,
              icon: Icon(
                favorite ? Icons.star_rounded : Icons.star_border_rounded,
              ),
              onPressed: disabled || project['pending'] == true
                  ? null
                  : () =>
                        _saveProjectChange({...project, 'favorite': !favorite}),
            ),
            Expanded(
              child: Text(
                project['name'],
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              key: ValueKey('ai-project-edit-$id'),
              tooltip: strings.edit,
              onPressed: disabled ? null : () => _editProject(project),
              icon: const Icon(Icons.edit_outlined),
            ),
            IconButton(
              key: ValueKey('ai-project-remove-$id'),
              tooltip: strings.aiProjectRemove,
              onPressed: disabled
                  ? null
                  : () => _saveProjectChange(project, remove: true),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
        if (project['pending'] == true)
          AckwrapNotice(message: strings.aiBackupReviewPath),
        SelectableText(
          project['directory'],
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Wrap(
          spacing: 10,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _tag(context, client?.displayName ?? '—'),
            Text(_targetText(project['source'] ?? '', project['model'] ?? '')),
            if (effort.isNotEmpty) _tag(context, effort),
            if (last > 0)
              Text(
                '${strings.aiProjectLast} · ${_localStamp(last)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            _aiAction(
              key: ValueKey('ai-project-resources-$id'),
              label: strings.aiResources,
              icon: Icons.inventory_2_outlined,
              onPressed: disabled
                  ? null
                  : () {
                      _resourceScope = id;
                      _resourceKind = '';
                      _resourceQuery = '';
                      _resourceNotice = null;
                      _go(_Tab.resources);
                    },
            ),
            _aiAction(
              key: ValueKey('ai-project-sessions-$id'),
              label: strings.aiSessions,
              icon: Icons.forum_outlined,
              onPressed: disabled ? null : () => _openProjectSessions(id),
            ),
            _aiAction(
              key: ValueKey('ai-project-launch-$id'),
              label: _launching == id
                  ? strings.aiProjectLaunching
                  : strings.aiProjectLaunch,
              icon: Icons.terminal_rounded,
              onPressed:
                  disabled || client == null || project['pending'] == true
                  ? null
                  : () => _launchProject(project, client),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _saveProjectChange(_Row project, {bool remove = false}) async {
    if (remove) {
      final yes = await _showAiDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text('${strings.aiProjectRemove} · ${project['name']}'),
          content: Text(strings.aiProjectRemoveHint),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              key: const ValueKey('ai-project-remove-confirm'),
              onPressed: () => Navigator.pop(d, true),
              child: Text(strings.aiProjectRemove),
            ),
          ],
        ),
      );
      if (!mounted || yes != true) return;
    }
    try {
      await _edit({
        'action': remove ? 'project_remove' : 'project_save',
        'project': project,
      });
      if (mounted) _updateState(() => _projectNotice = null);
    } catch (e) {
      if (mounted) {
        _updateState(() {
          _projectNotice = _projectError(e);
          _projectFailed = true;
        });
      }
    }
  }

  Future<void> _editProject([_Row? project]) async {
    final env = _environment;
    final saved = await _showAiDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ProjectEditor(
        clients: _installedClients,
        project: project,
        environment: env,
        label: _environmentLabel,
        windows: widget.clientPlatform.supportsWsl,
        describe: _targetText,
        pick: (value) =>
            _pickGlobalModel(allowCustom: false, initialValue: value),
        save: (p) => _edit({'action': 'project_save', 'project': p}),
      ),
    );
    if (mounted && saved == true) _updateState(() => _projectNotice = null);
  }

  Future<void> _launchProject(
    _Row project,
    AiCliClient client, {
    String? resumeSession,
  }) async {
    if (_busy || _launching != null || widget.call == null) return;
    _updateState(() {
      _launching = project['id'];
      _projectNotice = null;
    });
    final ref = {'id': project['id'], 'revision': project['revision']};
    var submitted = false;
    try {
      final integrator = _integrator;
      final status = await integrator.inspect(
        client,
        gatewayPort: _runningPort,
      );
      if (!mounted) return;
      if (!status.installed || status.executablePath.isEmpty) {
        throw ApiException(strings.aiCliNotInstalled);
      }
      if (status.parseError) throw ApiException(strings.aiProjectConfigInvalid);
      final result = await widget.call!(
        ManagementRoute.postAiPreview,
        body: {
          'action': 'project_launch_preview',
          'project': ref,
          'resume_session': ?resumeSession,
        },
      ) as Map;
      if (!mounted) return;
      final fresh = _Row.from(result['project'] as Map);
      for (final field in [
        'id',
        'revision',
        'environment',
        'directory',
        'client',
        'source',
        'model',
        'reasoning_effort',
        'launch_model',
      ]) {
        if (fresh[field] != project[field]) {
          throw ApiException(strings.aiProjectChanged);
        }
      }
      if (fresh['environment'] != _environment) {
        throw ApiException(strings.aiProjectChanged);
      }
      final bound = (fresh['source'] ?? '') != '';
      if (bound &&
          (!running ||
              result['instance'] != _status['instance'] ||
              result['port'] != _runningPort ||
              (fresh['launch_model'] ?? '') == '' ||
              status.detectedMode != AiClientDetectedMode.gateway ||
              !status.managedByAckwrap ||
              !status.dependsOnGateway(_runningPort) ||
              !integrator.matchesGateway(
                client,
                result['instance'] as String?,
              ))) {
        throw ApiException(strings.aiProjectConnect);
      }
      final useAgy =
          client == AiCliClient.antigravity && status.managedByAckwrap;
      if (useAgy &&
          (integrator.matchesManagedFiles(client) != true ||
              (status.detectedMode == AiClientDetectedMode.gateway &&
                  (!running ||
                      !status.dependsOnGateway(_runningPort) ||
                      !integrator.matchesGateway(
                        client,
                        _status['instance'] as String?,
                      ))))) {
        throw ApiException(strings.aiProjectConnect);
      }
      final resumeID = result['resume_id'] as String? ?? '';
      if (resumeSession != null && (!bound || resumeID.isEmpty)) {
        throw ApiException(strings.aiSessionUnavailable);
      }
      await widget.clientPlatform.launch(
        AiProjectLaunch(
          environment: _environment,
          directory: fresh['directory'],
          client: client,
          executable: status.executablePath,
          agyModel: useAgy ? status.activeModel : null,
          model: bound ? fresh['launch_model'] : '',
          effort: fresh['reasoning_effort'] ?? '',
          resumeID: resumeSession == null ? '' : resumeID,
        ),
      );
      submitted = true;
      if (!mounted) return;
      await _edit({'action': 'project_launched', 'project': ref});
      if (mounted) {
        _updateState(() {
          _projectFailed = false;
          _projectNotice = strings.aiProjectSubmitted;
        });
      }
    } catch (e) {
      if (mounted) {
        _updateState(() {
          _projectFailed = true;
          _projectNotice = submitted
              ? strings.aiProjectUnrecorded
              : e is ApiException
              ? _projectError(e)
              : strings.aiProjectLaunchFailed;
        });
      }
    } finally {
      if (mounted) _updateState(() => _launching = null);
    }
  }
}

class _ProjectEditor extends StatefulWidget {
  final List<AiCliClient> clients;
  const _ProjectEditor({
    required this.clients,
    required this.project,
    required this.environment,
    required this.label,
    required this.windows,
    required this.describe,
    required this.pick,
    required this.save,
  });
  final _Row? project;
  final String environment, label;
  final bool windows;
  final String Function(String, String) describe;
  final Future<AiModelSelection?> Function(String?) pick;
  final Future<bool> Function(_Row) save;

  @override
  State<_ProjectEditor> createState() => _ProjectEditorState();
}

class _ProjectEditorState extends State<_ProjectEditor> {
  late final _name = TextEditingController(text: widget.project?['name']);
  late final _directory = TextEditingController(
    text: widget.project?['directory'],
  );
  late String _client =
      widget.clients
          .where((c) => c.id == widget.project?['client'])
          .firstOrNull
          ?.id ??
      widget.clients.first.id;
  late String _source = widget.project?['source'] ?? '';
  late String _model = widget.project?['model'] ?? '';
  late String _effort = widget.project?['reasoning_effort'] ?? '';
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _directory.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _browse() async {
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: strings.aiProjectBrowse,
        windowsOptions: const WindowsOptions(lockParentWindow: true),
      );
      if (!mounted || uri == null) return;
      if (uri.scheme != 'file') throw const FormatException();
      _directory.text = uri.toFilePath();
      if (_name.text.trim().isEmpty) {
        _name.text =
            uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
      }
    } on Exception {
      if (mounted) setState(() => _error = strings.aiProjectInvalid);
    }
  }

  Future<void> _pick() async {
    final result = await widget.pick(
      _source.isEmpty
          ? null
          : _model.isEmpty
          ? 'route:$_source'
          : '$_source:$_model',
    );
    if (!mounted || result == null) return;
    setState(() {
      _source = result.isRoute ? result.routeId! : result.providerId!;
      _model = result.isRoute ? '' : result.modelId;
    });
  }

  Future<void> _save() async {
    final directory = _directory.text.trim();
    if (_name.text.trim().isEmpty ||
        !AiProjectLaunch.validDirectory(
          widget.environment,
          directory,
          windows: widget.windows,
        )) {
      setState(() => _error = strings.aiProjectInvalid);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.save({
        ...?widget.project,
        'name': _name.text.trim(),
        'environment': widget.environment,
        'directory': directory,
        'client': _client,
        'source': _source,
        'model': _model,
        'reasoning_effort': _effort,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _projectError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(
        '${widget.project == null ? strings.aiProjectAdd : strings.aiProjectEdit} · ${widget.label}',
      ),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            TextField(
              key: const ValueKey('ai-project-name'),
              controller: _name,
              enabled: !_busy,
              decoration: InputDecoration(labelText: strings.name),
            ),
            TextField(
              key: const ValueKey('ai-project-directory'),
              controller: _directory,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: strings.aiProjectDirectory,
                hintText: widget.environment == 'native'
                    ? null
                    : '/home/user/project',
                suffixIcon: widget.environment == 'native'
                    ? IconButton(
                        tooltip: strings.aiProjectBrowse,
                        icon: const Icon(Icons.folder_open),
                        onPressed: _busy ? null : _browse,
                      )
                    : null,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final c in widget.clients)
                  AckwrapChoice(
                    key: ValueKey('ai-project-client-${c.id}'),
                    label: c.displayName,
                    selected: _client == c.id,
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            if (_client != c.id) _effort = '';
                            _client = c.id;
                          }),
                  ),
              ],
            ),
            Text(widget.describe(_source, _model)),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _aiAction(
                  key: const ValueKey('ai-project-target'),
                  label: strings.aiPickerSelectModel,
                  onPressed: _busy ? null : _pick,
                ),
                if (_source.isNotEmpty)
                  TextButton(
                    key: const ValueKey('ai-project-reset'),
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _source = '';
                            _model = '';
                          }),
                    child: Text(strings.aiProjectDefault),
                  ),
              ],
            ),
            if (_source.isNotEmpty)
              Text(
                strings.aiProjectBindingHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (_client == 'codex' || _client == 'claude')
              _effortField(
                key: ValueKey('ai-project-effort-$_client'),
                value: _effort.isEmpty ? 'auto' : _effort,
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _effort = v == 'auto' ? '' : v),
              ),
            if (_error != null) AckwrapNotice(message: _error!, isError: true),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: Text(strings.cancel),
        ),
        FilledButton(
          key: const ValueKey('ai-project-save'),
          onPressed: _busy ? null : _save,
          child: Text(strings.save),
        ),
      ],
    ),
  );
}
