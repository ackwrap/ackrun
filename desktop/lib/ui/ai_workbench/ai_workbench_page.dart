import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ackwrap_api.dart';
import '../../ai_workbench/ai_client_integrator.dart';
import '../../l10n/desktop_language.dart';
import '../advanced_tool_widgets.dart';
import 'ai_model_catalog.dart';

part 'ai_clients_panel.dart';
part 'ai_gateway_metrics.dart';
part 'ai_library.dart';
part 'ai_editors.dart';
part 'ai_history.dart';

typedef AiCall = Future<Object?> Function(
  ManagementRoute route, {
  Object? body,
});
typedef _Row = Map<String, dynamic>;
List<_Row> _rows(Object? items) =>
    (items as List? ?? const []).map((v) => _Row.from(v as Map)).toList();

enum _Tab { overview, providers, models, routes, clients, usage, history }

class AiWorkbenchPage extends StatefulWidget {
  const AiWorkbenchPage({
    super.key,
    required this.call,
    this.refreshRevision = 0,
    this.clientIntegrator,
  });
  final AiCall? call;
  final int refreshRevision;
  final AiClientIntegrator? clientIntegrator;
  @override
  State<AiWorkbenchPage> createState() => _AiWorkbenchPageState();
}

class _AiWorkbenchPageState extends State<AiWorkbenchPage> {
  _Tab _tab = _Tab.overview;
  _Row _status = {}, _history = {};
  final Map<String, _Row> _providerTests = {};
  String? _testingProviderId;
  List<AiClientStatus> _cliStatuses = const [];
  String? _error, _key, _historyError;
  bool _busy = false;
  int _revision = 0;
  final _port = TextEditingController(text: '3426');

  AiClientIntegrator get _integrator =>
      widget.clientIntegrator ?? const AiClientIntegrator();

  void _updateState(VoidCallback fn) => setState(fn);

  bool get running => _status['running'] == true;
  bool get available => widget.call != null && _status['available'] == true;
  List<_Row> get providers => _rows(_status['workspace']?['providers']);
  List<_Row> get routes => _rows(_status['workspace']?['routes']);
  String get source => _status['source'] ?? '';
  String get _destination => [
    _name(source),
    if (_status['model'] != null) _status['model'],
  ].join('  /  ');
  String get endpoint =>
      'http://127.0.0.1:${_status['port']}${_status['protocol'] == 'openai' ? '/v1' : ''}';
  String _name(String id) =>
      [
        ...providers,
        ...routes,
      ].where((p) => p['id'] == id).firstOrNull?['name'] ??
      '—';
  bool _active(String id) =>
      id == source ||
      routes.any(
        (r) =>
            r['id'] == source &&
            _rows(r['members']).any((m) => m['provider'] == id),
      );

  @override
  void initState() {
    super.initState();
    _refresh();
    _refreshCliStatuses();
  }

  @override
  void didUpdateWidget(AiWorkbenchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The parent keys this page by connectionIdentity. Rebuilding the same
    // connection may create another callback without changing the gateway.
    if ((widget.call == null) != (oldWidget.call == null)) {
      _revision++;
      _busy = false;
      _key = null;
      _status = {};
      _history = {};
      _providerTests.clear();
      _testingProviderId = null;
      _historyError = null;
      _error = null;
      _refresh();
    } else if (widget.refreshRevision != oldWidget.refreshRevision) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _port.dispose();
    super.dispose();
  }

  void _refresh() => _send(ManagementRoute.getAiStatus);
  Future<void> _send(
    ManagementRoute route, {
    Object? body,
    bool propagate = false,
  }) async {
    final call = widget.call;
    if (call == null || _busy) {
      if (propagate) throw ApiException(strings.aiUnavailable);
      return;
    }
    final revision = ++_revision;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = _Row.from(await call(route, body: body) as Map);
      if (!mounted || revision != _revision) return;
      if (result['instance'] != _status['instance'] ||
          result['running'] != true) {
        _key = null;
      }
      if (route == ManagementRoute.postAiStart) {
        _key = result.remove('access_key') as String?;
      }
      _status = result;
      if (running) _port.text = '${result['port']}';
      if (result['workspace_error'] == true) _error = strings.aiStoreFailed;
      if (result['available'] == true &&
          result['workspace'] == null &&
          _error == null) {
        _error = strings.aiBackendNeeded;
      }
      if (route == ManagementRoute.getAiStatus && available) {
        try {
          final history = _Row.from(
            await call(ManagementRoute.getAiHistory) as Map,
          );
          if (!mounted || revision != _revision) return;
          _history = history;
          _historyError = null;
        } catch (e) {
          if (mounted && revision == _revision) {
            _historyError = advancedToolError(e);
          }
        }
      }
      await _refreshCliStatuses();
    } catch (e) {
      if (!mounted || revision != _revision) return;
      if (propagate) rethrow;
      _error = e is ApiException && e.statusCode == 404
          ? strings.aiUnavailable
          : advancedToolError(e);
    } finally {
      if (mounted && revision == _revision) setState(() => _busy = false);
    }
  }

  Future<bool> _edit(_Row body) async {
    await _send(ManagementRoute.postAiWorkspace, body: body, propagate: true);
    return true;
  }

  Future<void> _activate(_Row item, {String? model}) async {
    final initialRunning = running;
    final id = item['id'];
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AdvancedEditDialog<bool>(
        title:
            '${initialRunning ? strings.aiSwitch : strings.aiStart} · ${item['name']}',
        active: () => mounted,
        label: initialRunning ? strings.aiSwitch : strings.aiStart,
        content: (saving) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (model != null) Text('${strings.aiModel} · $model'),
            if (item.containsKey('members')) ...[
              Text(strings.aiRouteHint),
              for (final m in _rows(item['members']))
                Text('${_name(m['provider'])}  /  ${m['model']}'),
            ],
            if (initialRunning)
              Text(strings.aiSwitchHint)
            else
              advancedTextField(
                strings.aiPort,
                _port,
                enabled: !saving,
                keyboardType: TextInputType.number,
              ),
          ],
        ),
        submit: () async {
          final port = int.tryParse(_port.text) ?? 0;
          if (!initialRunning && (port < 1 || port > 65535)) {
            throw ApiException(strings.aiInvalid);
          }
          await _send(
            initialRunning
                ? ManagementRoute.postAiSwitch
                : ManagementRoute.postAiStart,
            body: {
              'source': id,
              'port': port,
              'model': ?model,
            },
            propagate: true,
          );
          if (mounted) setState(() => _tab = _Tab.clients);
          return true;
        },
      ),
    );
  }

  Future<void> _stop() async {
    final dependent = await _integrator.dependentClients(_runningPort);
    if (!mounted) return;
    final warning = dependent.isEmpty
        ? null
        : strings.aiCliStopDependentWarning(
            dependent.map((c) => c.displayName).join(', '),
          );
    final yes = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(strings.aiStop),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            Text(strings.aiConfirm),
            if (warning != null) AckwrapNotice(message: warning, isError: true),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text(strings.aiCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(strings.aiStop),
          ),
        ],
      ),
    );
    if (mounted && yes == true) await _send(ManagementRoute.postAiStop);
  }

  Future<void> _copy(String value, String message) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) AckwrapToastHost.show(context, message);
  }

  void _go(_Tab tab) {
    setState(() => _tab = tab);
    if (tab == _Tab.clients) {
      _refreshCliStatuses();
    } else if (tab == _Tab.history ||
        tab == _Tab.usage ||
        tab == _Tab.overview) {
      _refresh();
    }
  }

  Widget _navigation() {
    final items = [
      (strings.aiOverview, Icons.space_dashboard_outlined),
      (strings.aiProviders, Icons.dns_outlined),
      (strings.aiModels, Icons.view_in_ar_outlined),
      (strings.aiRouting, Icons.alt_route_rounded),
      (strings.aiClients, Icons.terminal_rounded),
      (strings.aiUsage, Icons.bar_chart_rounded),
      (strings.aiHistory, Icons.receipt_long_outlined),
    ];
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        AckwrapTabStrip(
          selected: _tab.index,
          children: [
            for (final tab in _Tab.values)
              AckwrapChoice(
                key: ValueKey('ai-tab-${tab.name}'),
                label: items[tab.index].$1,
                icon: items[tab.index].$2,
                selected: _tab == tab,
                tab: true,
                onPressed: () => _go(tab),
              ),
          ],
        ),
        AckwrapActionButton(
          label: strings.aiRefresh,
          icon: Icons.refresh,
          onPressed: _busy || widget.call == null ? null : _refresh,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AdvancedToolScroll(
      children: [
        _navigation(),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) AckwrapNotice(message: _error!, isError: true),
        if (!available && !_busy && _error == null)
          AckwrapNotice(message: strings.aiUnavailable, isError: true),
        if (available) ...[
          if (_historyError != null &&
              [_Tab.overview, _Tab.usage, _Tab.history].contains(_tab))
            AckwrapNotice(message: _historyError!, isError: true),
          if (_tab == _Tab.overview) ...[
            AdvancedToolSection(
              title: strings.aiGateway,
              description: running
                  ? '${strings.aiRunning}  ·  $_destination'
                  : strings.aiStopped,
              actions: running
                  ? [
                      AckwrapActionButton(
                        label: strings.aiClients,
                        icon: Icons.terminal,
                        onPressed: () => _go(_Tab.clients),
                      ),
                      _stopButton(),
                    ]
                  : [
                      AckwrapActionButton(
                        label: providers.isEmpty
                            ? strings.aiProviderAdd
                            : strings.aiProviders,
                        variant: AckwrapButtonVariant.primary,
                        icon: Icons.add,
                        onPressed: _busy
                            ? null
                            : () {
                                if (providers.isEmpty) {
                                  _openProvider();
                                } else {
                                  _go(_Tab.providers);
                                }
                              },
                      ),
                    ],
              child: running
                  ? _GatewayMetrics(status: _status)
                  : Text(strings.aiStartHint),
            ),
            _AiTrend(days: _rows(_history['days']), compact: true),
            _AiRequests(
              rows: _rows(_history['recent']),
              onAll: () => _go(_Tab.history),
            ),
          ],
          if (_tab == _Tab.providers) _library(false),
          if (_tab == _Tab.models) ..._modelPage(),
          if (_tab == _Tab.routes) _library(true),
          if (_tab == _Tab.clients) ..._clients(),
          if (_tab == _Tab.usage) ...[
            _AiTrend(days: _rows(_history['days'])),
            _ProviderTotals(rows: _rows(_history['recent'])),
          ],
          if (_tab == _Tab.history)
            _AiRequests(rows: _rows(_history['recent'])),
        ],
      ],
    );
  }

  Widget _stopButton() => AckwrapActionButton(
    label: strings.aiStop,
    icon: Icons.stop_circle_outlined,
    variant: AckwrapButtonVariant.dangerAction,
    onPressed: _busy ? null : _stop,
  );

  Future<void> _saveModel(String id, String model) async {
    final revision = _revision + 1;
    await _send(
      ManagementRoute.postAiWorkspace,
      body: {'action': 'save_model', 'id': id, 'model': model},
    );
    if (!mounted || revision != _revision || _error != null) return;
    final provider = providers.where((p) => p['id'] == id).firstOrNull;
    if (List<String>.from(provider?['models'] ?? []).contains(model)) {
      AckwrapToastHost.show(context, strings.aiModelSaved);
    } else {
      setState(() => _error = strings.aiStoreFailed);
    }
  }

  Widget _catalog() {
    final group = routes.where((r) => r['id'] == source).firstOrNull;
    final id = group == null
        ? source
        : _rows(group['members']).first['provider'];
    final provider = providers.where((p) => p['id'] == id).firstOrNull;
    return AiModelCatalog(
      key: ValueKey((_status['instance'], source)),
      instance: _status['instance'] as String?,
      saved: List<String>.from(provider?['models'] ?? []),
      onSave: provider == null || _busy
          ? null
          : (model) => _saveModel(id as String, model),
      load: () => widget.call!(ManagementRoute.getAiModels),
      copy: (model) => _copy(model, strings.aiIdCopied),
    );
  }

  List<Widget> _modelPage() {
    final saved = [
      for (final p in providers)
        for (final id in List<String>.from(p['models'] ?? [])) (p, id),
    ];
    return [
      AdvancedToolSection(
        title: strings.aiSavedModels,
        description: strings.aiPinHint,
        actions: [
          AckwrapActionButton(
            label: strings.aiProviders,
            icon: Icons.dns_outlined,
            onPressed: () => _go(_Tab.providers),
          ),
        ],
        child: Column(
          spacing: 8,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (saved.isEmpty) Text(strings.aiNoSavedModels),
            for (final (p, id) in saved)
              Row(
                children: [
                  Icon(
                    Icons.view_in_ar_outlined,
                    size: 18,
                    color: AckwrapTokens.of(context).accent,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(id, style: Theme.of(context).textTheme.titleSmall),
                        Text(
                          "${p['name']}  ·  ${p['protocol']}",
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: strings.aiCopyId,
                    onPressed: () => _copy(id, strings.aiIdCopied),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                  ),
                  if (source == p['id'] && _status['model'] == id)
                    _tag(context, strings.aiActive, active: true)
                  else
                    AckwrapActionButton(
                      label: running ? strings.aiSwitch : strings.aiStart,
                      onPressed: p['enabled'] == true && !_busy
                          ? () => _activate(p, model: id)
                          : null,
                    ),
                ],
              ),
          ],
        ),
      ),
      if (running) _catalog(),
    ];
  }

  List<Widget> _clients() {
    if (!running) {
      return [
        AdvancedToolSection(
          title: strings.aiClient,
          description: strings.aiClientOff,
          actions: [
            AckwrapActionButton(
              label: strings.aiProviders,
              onPressed: () => _go(_Tab.providers),
            ),
          ],
          child: Text(strings.aiClientHint),
        ),
        _cliIntegrationsSection(),
      ];
    }
    final open = _status['protocol'] == 'openai';
    return [
      AdvancedToolSection(
        title: '${strings.aiClient} · $_destination',
        description: strings.aiClientHint,
        actions: [_stopButton()],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                for (final label
                    in open
                        ? [
                            strings.aiOpenClient,
                            strings.aiChatClient,
                            strings.aiMessagesTranslatedClient,
                          ]
                        : [
                            strings.aiMessagesClient,
                            strings.aiResponsesTranslatedClient,
                            strings.aiChatTranslatedClient,
                          ])
                  _tag(context, label),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SelectableText(endpoint),
                AckwrapActionButton(
                  label: strings.aiCopyUrl,
                  icon: Icons.copy,
                  onPressed: () => _copy(endpoint, strings.aiUrlCopied),
                ),
                if (_key != null)
                  AckwrapActionButton(
                    label: strings.aiAccess,
                    icon: Icons.key_rounded,
                    variant: AckwrapButtonVariant.primary,
                    onPressed: () => _copy(_key!, strings.aiCopied),
                  ),
              ],
            ),
            Text(
              _key == null ? strings.aiLost : strings.aiOneTime,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (routes.any((r) => r['id'] == source))
              Text(strings.aiFirstProvider),
          ],
        ),
      ),
      _cliIntegrationsSection(),
      _catalog(),
    ];
  }
}

Widget _tag(BuildContext context, String label, {bool active = false}) {
  final t = AckwrapTokens.of(context);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: active ? t.successWash : t.panelInset(context),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Text(
      label,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: active ? t.success : t.secondary),
    ),
  );
}
