import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart';
import '../l10n/desktop_language.dart';
import '../ui/desktop_session.dart';
import '../ui/window_title_bar.dart';

typedef AiTrayRow = Map<String, dynamic>;
typedef AiTrayIntent = ({
  String kind,
  String? profile,
  int? updated,
  String? instance,
  String? revision,
});

String aiNoticeLabel(String? kind) => switch (kind) {
  'day' => strings.aiAlertDay,
  'month' => strings.aiAlertMonth,
  'quota' => strings.aiResetSoon,
  'failures' => strings.aiAlertFailures,
  _ => strings.aiAlerts,
};

List<AiTrayRow> _rows(Object? items) => [
  for (final item in items as List? ?? []) AiTrayRow.from(item as Map),
];

Map<String, Object?> aiSwitchBody(AiTrayRow state, String id, String? model) =>
    {
      'source': id,
      if (model != null && model.isNotEmpty) 'model': model,
      if (state['switch_revision'] != null) ...{
        'instance': state['instance'],
        'switch_revision': state['switch_revision'],
      },
    };

bool aiProfileMatches(
  AiTrayRow profile,
  AiTrayRow state, {
  bool checkFiles = false,
}) {
  if (state['running'] != true ||
      !checkFiles && _rows(profile['clients']).isNotEmpty) {
    return false;
  }
  if ((profile['default_source'] ?? '') != '' &&
      (profile['default_source'] != state['source'] ||
          (profile['default_model'] ?? '') != (state['model'] ?? ''))) {
    return false;
  }
  String normalized(Object? rows) {
    final entries = _rows(rows)
      ..sort((a, b) => '${a['client']}'.compareTo('${b['client']}'));
    return jsonEncode(entries);
  }

  return normalized(profile['bindings']) ==
      normalized(state['workspace']?['settings']?['client_bindings']);
}

class AiTrayMenu {
  AiTrayMenu(AiTrayRow status, int generation, {bool busy = false}) {
    if (status['available'] != true) return;
    labels['aiTitle'] = strings.aiWorkbenchPage;
    void add(
      String label,
      String kind, {
      AiTrayRow? target,
      String? model,
      bool checked = false,
    }) {
      final index = items.length;
      // Runners get opaque, single-generation commands. Only Dart holds target IDs.
      final key = '${kind == 'switch' ? 's' : 'o'}$generation.$index';
      labels['aiLabel$index'] =
          '${checked ? '✓  ' : ''}${label.replaceAll(RegExp(r'[\x00-\x1f]'), ' ')}';
      labels['aiAction$index'] = kind == 'label' || busy && kind != 'open'
          ? ''
          : key;
      items[key] = (kind: kind, target: target, model: model);
    }

    add(strings.aiOpenWorkbench, 'open');
    if (status['running'] != true || status['workspace_error'] == true) return;
    final w = status['workspace'];
    final providers = _rows(w?['providers']);
    final routes = _rows(w?['routes']);
    final settings = w?['settings'];
    final active = [
      ...providers,
      ...routes,
    ].where((v) => v['id'] == status['source']).firstOrNull;
    final label = [
      active?['name'] ?? '—',
      if ((status['model'] ?? '') != '') status['model'],
    ].join(' / ');
    add('${strings.aiGlobalDefault} · $label', 'label');
    if (status['switch_revision'] == null || status['instance'] == null) return;
    final choices = <String, ({AiTrayRow target, String? model})>{};
    for (final p in providers) {
      if (p['enabled'] != true) continue;
      final accounts = _rows(p['accounts']);
      if (p['requires_account'] == true &&
          !accounts.any(
            (a) =>
                a['enabled'] == true &&
                ((a['expires_at'] ?? 0) == 0 ||
                    a['expires_at'] > DateTime.now().millisecondsSinceEpoch),
          )) {
        continue;
      }
      final disabled = {
        for (final s in _rows(p['model_catalog']))
          if (s['disabled'] == true) s['id'],
      };
      for (final id in List<String>.from(p['models'] ?? [])) {
        if (disabled.contains(id)) continue;
        choices['${p['id']}:$id'] = (target: p, model: id);
      }
    }
    for (final r in routes) {
      choices['route:${r['id']}'] = (target: r, model: null);
    }
    final keys = <String>{
      ...List<String>.from(settings?['favorites'] ?? []),
      ...List<String>.from(settings?['recent_models'] ?? []),
      ...choices.keys.where((k) => k.startsWith('route:')),
      ...choices.keys,
    };
    for (final key in keys.where(choices.containsKey).take(10)) {
      final v = choices[key]!;
      final name = v.target['name'] as String;
      add(
        v.model == null ? name : '${v.model} · $name',
        'switch',
        target: v.target,
        model: v.model,
        checked:
            v.target['id'] == status['source'] &&
            (status['model'] ?? '') == (v.model ?? ''),
      );
    }
    add(strings.aiQuickSwitch, 'picker');
    final profiles = _rows(settings?['profiles']);
    if (profiles.isNotEmpty) add(strings.aiProfilesTitle, 'label');
    for (final p in profiles) {
      final label = _rows(p['clients']).isEmpty
          ? p['name'] as String
          : '${p['name']} · ${strings.aiVerifyFiles}';
      add(label, 'profile', target: p, checked: aiProfileMatches(p, status));
    }
  }
  bool matches(AiTrayMenu other) {
    if (!mapEquals(labels, other.labels) || items.length != other.items.length) {
      return false;
    }
    for (final entry in items.entries) {
      final a = entry.value;
      final b = other.items[entry.key];
      if (b == null ||
          a.kind != b.kind ||
          a.model != b.model ||
          a.target?['id'] != b.target?['id'] ||
          a.target?['updated_at'] != b.target?['updated_at']) {
        return false;
      }
    }
    return true;
  }

  final labels = <String, String>{};
  final items = <String, ({String kind, AiTrayRow? target, String? model})>{};
}

class AiTrayController {
  AiTrayController(this.session, this.showError);
  final DesktopSession session;
  final void Function(String) showError;
  final intent = ValueNotifier<AiTrayIntent?>(null);
  StreamSubscription<RealtimeEvent>? _events;
  Object? _owner;
  Timer? _timer;
  int _generation = 0, _request = 0;
  bool _disposed = false, _busy = false, _started = false;
  AiTrayRow _state = {};
  AiTrayMenu _menu = AiTrayMenu({}, 0);
  (String, Object?, Object?)? _published;
  final _pending = <String>{};
  final _seen = <String>{};
  AckwrapApi? get _api =>
      const {
            '127.0.0.1',
            'localhost',
            '::1',
          }.contains(session.endpoint?.host) &&
          (!session.hasSeenRealtime || session.realtimeLive)
      ? session.managementTransport
      : null;

  Future<void> start() async {
    if (_disposed) return;
    _started = true;
    session.addListener(_connectionChanged);
    _events = session.workspaceUpdates.listen(_onEvent);
    await _publish();
    _connectionChanged();
  }

  void _connectionChanged() {
    if (_disposed) return;
    final owner = _api;
    if (identical(_owner, owner)) return;
    _owner = owner;
    _timer?.cancel();
    _request++;
    _pending.clear();
    _seen.clear();
    intent.value = null;
    _busy = false;
    _state = {};
    unawaited(_publish());
    if (owner != null) unawaited(refresh());
  }

  void _onEvent(RealtimeEvent event) {
    _connectionChanged();
    if (_owner == null || _disposed) return;
    if (event.aiAlertId case final id?) {
      if (!_seen.contains(id)) _pending.add(id);
      if (_pending.length > 64) _pending.remove(_pending.first);
    }
    if (!const {
      'ai.gateway',
      'ai.provider',
      'ai.route',
      'ai.alert',
      'ai.budget',
      'local.realtime.connected',
    }.contains(event.type)) {
      return;
    }
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 140), refresh);
  }

  void languageChanged() {
    if (_started) unawaited(_publish());
  }

  Future<void> _publish() async {
    if (_disposed) return;
    // Keep native commands valid only while their labels AND targets match.
    final revision = (
      desktopLocale.toLanguageTag(),
      _state['instance'],
      _state['switch_revision'],
    );
    if (_published == revision &&
        _menu.matches(AiTrayMenu(_state, _generation, busy: _busy))) {
      return;
    }
    final next = AiTrayMenu(_state, ++_generation, busy: _busy);
    _menu = next;
    _published = null;
    final sent = await syncDesktopTrayLanguage(next.labels);
    if (sent && identical(_menu, next)) _published = revision;
  }

  Future<void> refresh() async {
    final api = _api;
    if (api == null || _disposed) return;
    final ticket = ++_request;
    try {
      final status = AiTrayRow.from(
        await api.callManagement(ManagementRoute.getAiStatus) as Map,
      );
      if (_disposed || ticket != _request || !identical(api, _api)) return;
      _state = status['workspace_error'] == true ? {} : status;
      await _publish();
      if (_disposed || ticket != _request || !identical(api, _api)) return;
      for (final item in _rows(_state['alerts']).reversed) {
        final id = item['id'] as String;
        if (!_pending.remove(id) || !_seen.add(id)) continue;
        if (_seen.length > 64) _seen.remove(_seen.first);
        final text = aiNoticeLabel(item['kind']);
        if (_state['workspace']?['settings']?['alerts']?['system'] == true) {
          try {
            final ok = await ackwrapWindowChannel.invokeMethod<bool>(
              'aiNotify',
              {
                'title': strings.aiWorkbenchPage,
                'body': text,
                'target': item['kind'] == 'failures' ? 'history' : 'usage',
              },
            );
            if (_disposed || ticket != _request || !identical(api, _api)) {
              return;
            }
            if (ok == true) continue;
          } on PlatformException {
            /* In-app notice remains available. */
          }
        }
        showError(text);
      }
      _pending.removeWhere(_seen.contains);
    } catch (_) {
      if (!_disposed && ticket == _request) {
        _state = {};
        await _publish();
      }
    }
  }

  Future<void> select(String key) async {
    final api = _api;
    if (_disposed || api == null || !identical(api, _owner)) return;
    final pick = _menu.items[key];
    if (key == 'usage' || key == 'history') {
      _open(key, null);
      return;
    }
    if (_busy || pick == null || pick.kind == 'label') return;
    if (pick.kind != 'switch') {
      _open(pick.kind, pick.target);
      return;
    }
    _busy = true;
    final body = aiSwitchBody(_state, pick.target!['id'], pick.model);
    unawaited(_publish());
    var failed = false;
    try {
      final result = await api.callManagement(
        ManagementRoute.postAiSwitch,
        body: body,
      ) as Map;
      failed =
          result['instance'] != body['instance'] ||
          result['source'] != body['source'] ||
          (result['model'] ?? '') != (body['model'] ?? '');
    } catch (_) {
      failed = true;
    }
    if (_disposed || !identical(api, _owner) || !identical(api, _api)) return;
    _busy = false;
    await refresh();
    if (_disposed || !identical(api, _api)) return;
    if (failed &&
        (_state['instance'] != body['instance'] ||
            _state['source'] != body['source'] ||
            (_state['model'] ?? '') != (body['model'] ?? ''))) {
      await ackwrapWindowChannel.invokeMethod<void>('showAiWindow');
      if (!_disposed && identical(api, _api)) {
        _open('open', null);
        showError(strings.aiSwitchFailed);
      }
    }
  }

  void _open(String kind, AiTrayRow? profile) {
    intent.value = (
      kind: kind,
      profile: profile?['id'] as String?,
      updated: profile?['updated_at'] as int?,
      instance: _state['instance'] as String?,
      revision: _state['switch_revision'] as String?,
    );
    session.goTo(DesktopPage.aiWorkbench);
  }

  void dispose() {
    _disposed = true;
    session.removeListener(_connectionChanged);
    _timer?.cancel();
    _events?.cancel();
    intent.dispose();
  }
}
