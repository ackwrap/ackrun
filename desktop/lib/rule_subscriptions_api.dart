part of 'routing_api.dart';

typedef RuleSubscriptionDraft = ({
  String name,
  String tag,
  String url,
  String format,
  bool enabled,
  bool useProxy,
  String syncMode,
  String syncTime,
  int syncDay,
});

const ruleSubscriptionFormats = ['auto', 'binary', 'source', 'clash'];
const ruleSubscriptionSyncModes = ['off', 'daily', 'weekly', 'monthly'];
final _unsafeSubscriptionName = RegExp(r'[@?=#/\\]');
final _subscriptionTag = RegExp(r'^[a-zA-Z0-9_-]+$');
final _subscriptionTime = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d$');

String? validateRuleSubscriptionName(String name) =>
    name.trim().isEmpty ? strings.enterSubscriberName : null;

String? validateRuleSubscriptionTag(String tag) =>
    tag.trim().isEmpty || _subscriptionTag.hasMatch(tag.trim())
    ? null
    : strings.tagCanOnlyContainLettersNumbers;

String? validateRuleSubscriptionUrl(String url, {bool replacing = false}) {
  final text = url.trim();
  if (replacing && text.isEmpty) return null;
  final parsed = Uri.tryParse(text);
  return parsed != null &&
          (parsed.scheme == 'http' || parsed.scheme == 'https') &&
          parsed.host.isNotEmpty &&
          !RegExp(r'\s').hasMatch(text) &&
          !hasLibraryControlCharacters(text)
      ? null
      : strings.enterValidHttpSDownloadAddress;
}

String? validateRuleSubscriptionTime(String value) =>
    value.trim().isEmpty || _subscriptionTime.hasMatch(value.trim())
    ? null
    : strings.enterMinutesSecondsEG04;

String? validateRuleSubscriptionDay(String mode, int? day) {
  if (mode == 'weekly' && (day == null || day < 0 || day > 6)) {
    return strings.enter060OnSunday;
  }
  if (mode == 'monthly' && (day == null || day < 1 || day > 31)) {
    return strings.enter131;
  }
  return null;
}

class DesktopRouteSubscription {
  const DesktopRouteSubscription._({
    required this.id,
    required this.name,
    required this.tag,
    required this.enabled,
    required this.format,
    required this.syncStatus,
    required this.syncProgress,
    required this.useProxy,
    required this.syncMode,
    required this.syncTime,
    required this.syncDay,
    required this.updatedAt,
    required this._stored,
  });

  final int id;
  final String name, tag, format, syncStatus, syncMode, syncTime;
  final int? syncDay, updatedAt;
  final bool enabled;
  final bool? useProxy;
  final double syncProgress;

  // PUT replaces the whole record. Carry the stored name and URL only inside
  // the API layer, not in display metadata, form state or a request receipt.
  final RuleSubscriptionDraft? _stored;

  bool get canEdit => _stored != null;
  bool get canPreview => format == 'source' || format == 'clash';
  bool get syncing => syncStatus == 'syncing';
}

class RuleSubscriptionChanged implements Exception {
  const RuleSubscriptionChanged();
}

class RuleSubscriptionReferenceExists implements Exception {
  const RuleSubscriptionReferenceExists();
}

typedef RuleSubscriptionPreview = ({String json, bool partial});

extension RuleSubscriptionsApi on RoutingApi {
  static const _subscriptionPath = ['rules', 'subscriptions'];
  static ApiException get _invalid =>
      ApiException(strings.formatOfRuleSubscriptionInterfaceResponse);

  /// Metadata only. This neither downloads nor previews a subscription.
  Future<List<DesktopRouteSubscription>> listRuleSubscriptions() async {
    final data = await _request('GET', _subscriptionPath);
    if (data is! List) throw _invalid;
    final items = data.map(_parseRuleSubscription).toList(growable: false);
    if (items.map((item) => item.id).toSet().length != items.length) {
      throw _invalid;
    }
    return List.unmodifiable(items);
  }

  Future<DesktopRouteSubscription> createRuleSubscription(
    RuleSubscriptionDraft draft,
  ) async => _parseRuleSubscription(
    await _request('POST', _subscriptionPath, body: _subscriptionBody(draft)),
  );

  Future<DesktopRouteSubscription> updateRuleSubscription(
    DesktopRouteSubscription existing,
    RuleSubscriptionDraft draft,
  ) async {
    final body = _subscriptionBody(draft, existing: existing);
    await _requireSubscriptionCurrent(existing);
    return _replaceSubscription(existing.id, body);
  }

  Future<DesktopRouteSubscription> toggleRuleSubscription(
    DesktopRouteSubscription existing,
  ) async {
    final latest = await _requireSubscriptionCurrent(existing);
    final stored = latest._stored;
    if (stored == null) throw const RuleSubscriptionChanged();
    return _replaceSubscription(latest.id, {
      ..._subscriptionBody(stored),
      'enabled': !latest.enabled,
    });
  }

  Future<void> deleteRuleSubscription(DesktopRouteSubscription existing) async {
    await _requireSubscriptionCurrent(existing);
    await _subscriptionAction('DELETE', [
      ..._subscriptionPath,
      '${existing.id}',
    ]);
  }

  Future<void> syncRuleSubscription(DesktopRouteSubscription existing) =>
      _subscriptionAction('POST', [
        ..._subscriptionPath,
        '${existing.id}',
        'sync',
      ]);

  Future<void> syncAllRuleSubscriptions() =>
      _subscriptionAction('POST', [..._subscriptionPath, 'sync']);

  Future<RuleSubscriptionPreview> previewRuleSubscription(
    DesktopRouteSubscription existing,
  ) async {
    if (!existing.canPreview) {
      throw ApiException(strings.thisFormatDoesNotHaveJpon);
    }
    final data = await _request('GET', [
      ..._subscriptionPath,
      '${existing.id}',
      'content',
    ]);
    if (data case {
      'version': final int version,
      'rules': final List rules,
    } when version > 0 && version <= 255) {
      // Render only known rule predicates, never an arbitrary document.
      final preview = _RuleSubscriptionPreviewBuilder();
      final safe = preview.rules(rules, 0);
      return (
        json: const JsonEncoder.withIndent(
          '  ',
        ).convert({'version': version, 'rules': safe}),
        partial: preview.partial || (data as Map).length != 2,
      );
    }
    throw _invalid;
  }

  Future<DesktopRouteSubscription> _requireSubscriptionCurrent(
    DesktopRouteSubscription existing,
  ) async {
    // Sync progress can change at any time, but an observed config change
    // must not be overwritten by a stale edit, toggle or delete.
    final latest = (await listRuleSubscriptions())
        .where((item) => item.id == existing.id)
        .firstOrNull;
    if (latest == null ||
        existing._stored == null ||
        latest._stored != existing._stored) {
      throw const RuleSubscriptionChanged();
    }
    return latest;
  }

  Future<DesktopRouteSubscription> _replaceSubscription(
    int id,
    Map<String, Object?> body,
  ) async {
    final data = await _request('PUT', [
      ..._subscriptionPath,
      '$id',
    ], body: body);
    final item = _parseRuleSubscription(data);
    if (item.id != id) throw _invalid;
    return item;
  }

  Future<void> _subscriptionAction(String method, List<String> path) async {
    if (await _request(method, path) case {'success': true}) return;
    throw _invalid;
  }
}

Map<String, Object?> _subscriptionBody(
  RuleSubscriptionDraft draft, {
  DesktopRouteSubscription? existing,
}) {
  final stored = existing?._stored;
  if (existing != null && stored == null) throw const RuleSubscriptionChanged();
  final name = draft.name.trim();
  final url = draft.url.trim();
  final address = url.isEmpty ? stored?.url ?? '' : url;
  final error =
      validateRuleSubscriptionName(name) ??
      validateRuleSubscriptionTag(draft.tag) ??
      validateRuleSubscriptionUrl(address) ??
      (draft.syncMode == 'off'
          ? null
          : validateRuleSubscriptionTime(draft.syncTime)) ??
      validateRuleSubscriptionDay(draft.syncMode, draft.syncDay);
  if (error != null ||
      !ruleSubscriptionFormats.contains(draft.format) ||
      !ruleSubscriptionSyncModes.contains(draft.syncMode)) {
    throw ArgumentError(error ?? strings.ruleSubscriptionFormatOrCycleNot);
  }
  return {
    'name': existing != null && name == existing.name ? stored!.name : name,
    'url': address,
    'tag': draft.tag.trim(),
    'format': draft.format,
    'enabled': draft.enabled,
    'use_proxy': draft.useProxy,
    'sync_mode': draft.syncMode,
    'sync_time': draft.syncTime.trim(),
    'sync_weekday': draft.syncDay,
  };
}

DesktopRouteSubscription _parseRuleSubscription(Object? data) {
  if (data case {
    'id': final int id,
    'name': final String rawName,
    'tag': final String tag,
    'enabled': final bool enabled,
    'format': final String format,
    'sync_status': final String status,
    'sync_progress': final num progress,
  } when id > 0 && progress >= 0 && progress <= 100) {
    final validTag = _subscriptionTag.hasMatch(tag);
    final knownFormat = ruleSubscriptionFormats.contains(format);
    final mode = data['sync_mode'];
    final knownMode = ruleSubscriptionSyncModes.contains(mode);
    final time = data['sync_time'];
    final day = data['sync_weekday'];
    final proxy = data['use_proxy'];
    final url = data['url'];
    return DesktopRouteSubscription._(
      id: id,
      name: _unsafeSubscriptionName.hasMatch(rawName)
          ? strings.ruleSubscription(id.toString())
          : libraryDisplayLabel(
              rawName,
              strings.ruleSubscription(id.toString()),
            ),
      tag: validTag ? tag : '—',
      enabled: enabled,
      format: knownFormat ? format : '—',
      syncStatus:
          const {'idle', 'updated', 'syncing', 'failed'}.contains(status)
          ? status
          : '',
      syncProgress: progress.toDouble(),
      syncMode: knownMode ? mode as String : '',
      syncTime: time is String && _subscriptionTime.hasMatch(time) ? time : '—',
      syncDay: day is int && day >= 0 && day <= 31 ? day : null,
      useProxy: proxy is bool ? proxy : null,
      updatedAt: data['updated_at'] is int ? data['updated_at'] as int : null,
      stored:
          validTag &&
              knownFormat &&
              knownMode &&
              time is String &&
              day is int &&
              proxy is bool &&
              url is String
          ? (
              name: rawName,
              tag: tag,
              enabled: enabled,
              url: url,
              format: format,
              syncMode: mode as String,
              syncTime: time,
              syncDay: day,
              useProxy: proxy,
            )
          : null,
    );
  }
  throw RuleSubscriptionsApi._invalid;
}

class _RuleSubscriptionPreviewBuilder {
  // Metadata, unknown keys and values that resemble credentials are omitted.
  static const _fields = {
    'type',
    'mode',
    'invert',
    'query_type',
    'network',
    'domain',
    'domain_suffix',
    'domain_keyword',
    'domain_regex',
    'source_ip_cidr',
    'ip_cidr',
    'source_port',
    'source_port_range',
    'port',
    'port_range',
    'process_name',
    'process_path',
    'process_path_regex',
    'package_name',
    'package_name_regex',
    'network_type',
    'network_is_expensive',
    'network_is_constrained',
    'wifi_ssid',
    'wifi_bssid',
    'default_interface_address',
  };
  static final _secretLike = RegExp(
    r'://|@|(?:\b(?:token|key|password|passwd|secret|uuid)\s*[=:])'
    r'|\b(?:Bearer|Basic)\s+',
    caseSensitive: false,
  );
  int _remaining = 16000;
  bool partial = false;

  List<Map<String, Object?>> rules(List input, int depth) {
    final output = <Map<String, Object?>>[];
    for (final item in input) {
      if (depth > 8 || _remaining < 128) {
        partial = true;
        break;
      }
      if (item is! Map<String, Object?>) {
        partial = true;
        continue;
      }
      _remaining -= 24;
      final safe = <String, Object?>{};
      for (final MapEntry(:key, :value) in item.entries) {
        if (key == 'rules' && value is List && item['type'] == 'logical') {
          safe[key] = rules(value, depth + 1);
        } else if (_fields.contains(key) && _remaining > 0) {
          _remaining -= key.length + 16;
          if (value is List) {
            safe[key] = [for (final entry in value) ?_scalar(entry)];
          } else if (_scalar(value) case final accepted?) {
            safe[key] = accepted;
          }
        } else {
          partial = true;
        }
      }
      if (safe.isNotEmpty) output.add(safe);
    }
    return output;
  }

  Object? _scalar(Object? value) {
    if (_remaining > 0) {
      if (value is String &&
          value.length <= 512 &&
          !hasLibraryControlCharacters(value) &&
          !_secretLike.hasMatch(value)) {
        _remaining -= value.length + 16;
        return value;
      }
      if (value is num || value is bool) {
        _remaining -= 16;
        return value;
      }
    }
    partial = true;
    return null;
  }
}
