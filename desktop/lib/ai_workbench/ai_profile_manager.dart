import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../desktop_preferences.dart';

enum AiProfileTargetCli {
  claudeCode('claude', 'Claude Code'),
  codex('codex', 'Codex CLI');

  const AiProfileTargetCli(this.id, this.displayName);
  final String id;
  final String displayName;

  static AiProfileTargetCli? parse(Object? raw) => switch (raw) {
    final String s => values.where((v) => v.id == s).firstOrNull,
    _ => null,
  };
}

enum AiProfileMode {
  officialAccount('official_account'),
  apiEndpoint('api_endpoint');

  const AiProfileMode(this.wire);
  final String wire;

  static AiProfileMode parse(Object? raw) =>
      raw == 'official_account' ? officialAccount : apiEndpoint;
}

class AiApiProfile {
  const AiApiProfile({
    required this.id,
    required this.name,
    required this.cli,
    required this.mode,
    this.baseUrl = '',
    this.apiKey = '',
    this.defaultModel = '',
    this.priceMultiplier = 1.0,
  });

  final String id;
  final String name;
  final AiProfileTargetCli cli;
  final AiProfileMode mode;
  final String baseUrl;
  final String apiKey;
  final String defaultModel;
  final double priceMultiplier;

  String get maskedKey => maskSecretValue(apiKey);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'cli': cli.id,
    'mode': mode.wire,
    'base_url': baseUrl,
    'api_key': apiKey,
    'default_model': defaultModel,
    'price_multiplier': priceMultiplier,
  };

  static AiApiProfile? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final cli = AiProfileTargetCli.parse(raw['cli']);
    final id = raw['id'];
    final name = raw['name'];
    if (cli == null || id is! String || id.isEmpty || name is! String || name.trim().isEmpty) {
      return null;
    }
    final multRaw = raw['price_multiplier'];
    final mult = multRaw is num && multRaw > 0 ? multRaw.toDouble() : 1.0;
    return AiApiProfile(
      id: id,
      name: name.trim(),
      cli: cli,
      mode: AiProfileMode.parse(raw['mode']),
      baseUrl: raw['base_url'] is String ? (raw['base_url'] as String).trim() : '',
      apiKey: raw['api_key'] is String ? (raw['api_key'] as String).trim() : '',
      defaultModel: raw['default_model'] is String
          ? (raw['default_model'] as String).trim()
          : '',
      priceMultiplier: mult,
    );
  }
}

typedef AiCliInspection = ({
  AiProfileTargetCli cli,
  String targetPath,
  bool configExists,
  bool baselineBackupExists,
  bool hasOfficialOAuthLogin,
  String activeBaseUrl,
  String activeMaskedKey,
  String activeModel,
  String? activeProfileId,
});

typedef AiProfileApplyPlan = ({
  AiApiProfile profile,
  List<AiProfileFileDiff> diffs,
  bool preservesOfficialOAuth,
});

typedef AiProfileFileDiff = ({
  String filePath,
  String beforeRedacted,
  String afterRedacted,
});

typedef AiProfileValidationResult = ({
  bool ok,
  int? statusCode,
  int latencyMs,
  String message,
});

String maskSecretValue(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.length <= 8) return '****';
  final head = trimmed.substring(0, 4);
  final tail = trimmed.substring(trimmed.length - 4);
  return '$head****$tail';
}

typedef AiHttpProbe =
    Future<({int statusCode, String body})> Function(
      Uri uri,
      Map<String, String> headers,
      Duration timeout,
    );

class AiProfileManager {
  AiProfileManager({
    this.homeDirectoryOverride,
    this.profilesFileOverride,
    AiHttpProbe? httpProbe,
  }) : _httpProbe = httpProbe ?? _defaultHttpProbe;

  final Directory? homeDirectoryOverride;
  final File? profilesFileOverride;
  final AiHttpProbe _httpProbe;

  Directory? resolveHomeDirectory() {
    if (homeDirectoryOverride != null) return homeDirectoryOverride;
    final env = Platform.environment;
    final candidate = Platform.isWindows
        ? (env['USERPROFILE'] ?? env['HOME'])
        : env['HOME'];
    if (candidate == null || candidate.trim().isEmpty) return null;
    return Directory(candidate.trim());
  }

  File? get _profilesFile =>
      profilesFileOverride ?? desktopPreferenceFile('ai-profiles.json');

  Future<({List<AiApiProfile> profiles, Map<AiProfileTargetCli, String> activeIds})>
  loadWorkspace() async {
    final file = _profilesFile;
    if (file == null || !file.existsSync()) {
      return (profiles: const <AiApiProfile>[], activeIds: const <AiProfileTargetCli, String>{});
    }
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) {
        return (profiles: const <AiApiProfile>[], activeIds: const <AiProfileTargetCli, String>{});
      }
      final items = <AiApiProfile>[];
      final rawList = decoded['profiles'];
      if (rawList is List) {
        for (final entry in rawList) {
          if (AiApiProfile.fromJson(entry) case final p?) items.add(p);
        }
      }
      final active = <AiProfileTargetCli, String>{};
      final rawActive = decoded['active'];
      if (rawActive is Map) {
        for (final cli in AiProfileTargetCli.values) {
          if (rawActive[cli.id] case final String id when id.isNotEmpty) {
            active[cli] = id;
          }
        }
      }
      return (profiles: items, activeIds: active);
    } catch (_) {
      return (profiles: const <AiApiProfile>[], activeIds: const <AiProfileTargetCli, String>{});
    }
  }

  Future<void> saveWorkspace({
    required List<AiApiProfile> profiles,
    required Map<AiProfileTargetCli, String> activeIds,
  }) async {
    final file = _profilesFile;
    if (file == null) throw const FileSystemException();
    final payload = const JsonEncoder.withIndent('  ').convert({
      'profiles': [for (final p in profiles) p.toJson()],
      'active': {
        for (final entry in activeIds.entries) entry.key.id: entry.value,
      },
    });
    _atomicReplaceSync(file, '$payload\n');
  }

  Future<List<AiCliInspection>> inspectLocalClis({
    Map<AiProfileTargetCli, String> activeIds = const {},
  }) async {
    final list = <AiCliInspection>[];
    for (final cli in AiProfileTargetCli.values) {
      list.add(await inspectCli(cli, activeProfileId: activeIds[cli]));
    }
    return list;
  }

  Future<AiCliInspection> inspectCli(
    AiProfileTargetCli cli, {
    String? activeProfileId,
  }) async {
    final home = resolveHomeDirectory();
    final sep = Platform.pathSeparator;
    if (home == null) {
      return (
        cli: cli,
        targetPath: '',
        configExists: false,
        baselineBackupExists: false,
        hasOfficialOAuthLogin: false,
        activeBaseUrl: '',
        activeMaskedKey: '',
        activeModel: '',
        activeProfileId: activeProfileId,
      );
    }
    if (cli == AiProfileTargetCli.claudeCode) {
      final settingsFile = File('${home.path}$sep.claude${sep}settings.json');
      final oauthFile = File('${home.path}$sep.claude.json');
      final exists = settingsFile.existsSync();
      final baseline = File('${settingsFile.path}.ackwrap.baseline.bak').existsSync();
      var hasOAuth = false;
      if (oauthFile.existsSync()) {
        try {
          final raw = jsonDecode(oauthFile.readAsStringSync());
          hasOAuth = raw is Map && raw['oauthAccount'] != null;
        } catch (_) {}
      }
      var baseUrl = '';
      var maskedKey = '';
      var model = '';
      if (exists) {
        try {
          final raw = jsonDecode(settingsFile.readAsStringSync());
          if (raw is Map && raw['env'] is Map) {
            final env = raw['env'] as Map;
            baseUrl = _str(env['ANTHROPIC_BASE_URL']);
            final key = _str(env['ANTHROPIC_AUTH_TOKEN']).isNotEmpty
                ? _str(env['ANTHROPIC_AUTH_TOKEN'])
                : _str(env['ANTHROPIC_API_KEY']);
            maskedKey = maskSecretValue(key);
            model = _str(env['ANTHROPIC_MODEL']);
          }
        } catch (_) {}
      }
      return (
        cli: cli,
        targetPath: settingsFile.path,
        configExists: exists,
        baselineBackupExists: baseline,
        hasOfficialOAuthLogin: hasOAuth,
        activeBaseUrl: baseUrl,
        activeMaskedKey: maskedKey,
        activeModel: model,
        activeProfileId: activeProfileId,
      );
    }

    final configFile = File('${home.path}$sep.codex${sep}config.toml');
    final authFile = File('${home.path}$sep.codex${sep}auth.json');
    final exists = configFile.existsSync();
    final baseline =
        File('${configFile.path}.ackwrap.baseline.bak').existsSync() ||
        File('${authFile.path}.ackwrap.baseline.bak').existsSync();
    var hasOAuth = false;
    var maskedKey = '';
    if (authFile.existsSync()) {
      try {
        final raw = jsonDecode(authFile.readAsStringSync());
        if (raw is Map) {
          hasOAuth = raw['tokens'] != null;
          maskedKey = maskSecretValue(_str(raw['OPENAI_API_KEY']));
        }
      } catch (_) {}
    }
    var baseUrl = '';
    var model = '';
    if (exists) {
      try {
        final text = configFile.readAsStringSync();
        baseUrl = _extractTomlValue(text, 'base_url');
        model = _extractTomlTopValue(text, 'model');
      } catch (_) {}
    }
    return (
      cli: cli,
      targetPath: configFile.path,
      configExists: exists,
      baselineBackupExists: baseline,
      hasOfficialOAuthLogin: hasOAuth,
      activeBaseUrl: baseUrl,
      activeMaskedKey: maskedKey,
      activeModel: model,
      activeProfileId: activeProfileId,
    );
  }

  Future<AiProfileValidationResult> validateProfile(AiApiProfile profile) async {
    if (profile.mode == AiProfileMode.officialAccount) {
      return (
        ok: true,
        statusCode: null,
        latencyMs: 0,
        message: 'Official account mode clears API overrides without remote key probe.',
      );
    }
    final base = profile.baseUrl.trim().isEmpty
        ? (profile.cli == AiProfileTargetCli.claudeCode
              ? 'https://api.anthropic.com'
              : 'https://api.openai.com/v1')
        : profile.baseUrl.trim();
    final parsed = Uri.tryParse(base);
    if (parsed == null ||
        (parsed.scheme != 'https' && parsed.scheme != 'http') ||
        parsed.host.isEmpty) {
      return (
        ok: false,
        statusCode: null,
        latencyMs: 0,
        message: 'Invalid Base URL',
      );
    }
    if (profile.apiKey.trim().isEmpty) {
      return (
        ok: false,
        statusCode: null,
        latencyMs: 0,
        message: 'API Key is empty',
      );
    }
    final normalizedPath = parsed.path.endsWith('/v1') || parsed.path.contains('/v1/')
        ? '${parsed.path.replaceAll(RegExp(r'/+$'), '')}/models'
        : '${parsed.path.replaceAll(RegExp(r'/+$'), '')}/v1/models';
    final probeUri = parsed.replace(path: normalizedPath);
    final headers = profile.cli == AiProfileTargetCli.claudeCode
        ? <String, String>{
            'x-api-key': profile.apiKey.trim(),
            'Authorization': 'Bearer ${profile.apiKey.trim()}',
            'anthropic-version': '2023-06-01',
          }
        : <String, String>{
            'Authorization': 'Bearer ${profile.apiKey.trim()}',
          };
    final watch = Stopwatch()..start();
    try {
      final res = await _httpProbe(
        probeUri,
        headers,
        const Duration(seconds: 8),
      );
      watch.stop();
      final ok = res.statusCode >= 200 && res.statusCode < 300;
      return (
        ok: ok,
        statusCode: res.statusCode,
        latencyMs: watch.elapsedMilliseconds,
        message: 'HTTP ${res.statusCode} · ${watch.elapsedMilliseconds} ms',
      );
    } catch (error) {
      watch.stop();
      return (
        ok: false,
        statusCode: null,
        latencyMs: watch.elapsedMilliseconds,
        message: error.runtimeType.toString(),
      );
    }
  }

  Future<AiProfileApplyPlan> planApply(AiApiProfile profile) async {
    final prepared = await _prepareWrites(profile);
    return (
      profile: profile,
      preservesOfficialOAuth: prepared.preservesOAuth,
      diffs: [
        for (final w in prepared.writes)
          (
            filePath: w.file.path,
            beforeRedacted: w.beforeRedacted,
            afterRedacted: w.afterRedacted,
          ),
      ],
    );
  }

  Future<void> applyProfile(AiApiProfile profile) async {
    if (profile.mode == AiProfileMode.apiEndpoint &&
        profile.apiKey.trim().isEmpty) {
      throw const FormatException('API Key is required for API endpoint profile');
    }
    final prepared = await _prepareWrites(profile);
    for (final w in prepared.writes) {
      _writeWithBackupAndBaselineSync(
        w.file,
        existing: w.existingContent,
        nextContent: w.nextContent,
      );
    }
  }

  Future<bool> restoreBaseline(AiProfileTargetCli cli) async {
    final home = resolveHomeDirectory();
    if (home == null) return false;
    final sep = Platform.pathSeparator;
    final targets = cli == AiProfileTargetCli.claudeCode
        ? [File('${home.path}$sep.claude${sep}settings.json')]
        : [
            File('${home.path}$sep.codex${sep}config.toml'),
            File('${home.path}$sep.codex${sep}auth.json'),
          ];
    var restoredAny = false;
    for (final file in targets) {
      final baseline = File('${file.path}.ackwrap.baseline.bak');
      if (!baseline.existsSync()) continue;
      final content = baseline.readAsStringSync();
      _atomicReplaceSync(file, content);
      restoredAny = true;
    }
    return restoredAny;
  }

  Future<({bool preservesOAuth, List<_PlannedFileWrite> writes})> _prepareWrites(
    AiApiProfile profile,
  ) async {
    final home = resolveHomeDirectory();
    if (home == null) {
      throw const FileSystemException('Home directory unavailable');
    }
    final sep = Platform.pathSeparator;
    if (profile.cli == AiProfileTargetCli.claudeCode) {
      final settingsFile = File('${home.path}$sep.claude${sep}settings.json');
      final oauthFile = File('${home.path}$sep.claude.json');
      final hasOAuth = oauthFile.existsSync();
      final exists = settingsFile.existsSync();
      final existing = exists ? settingsFile.readAsStringSync() : '';
      final beforeMap = _decodeJsonObjectOrEmpty(existing);
      final afterMap = Map<String, Object?>.from(beforeMap);
      final env = beforeMap['env'] is Map
          ? Map<String, Object?>.from(beforeMap['env'] as Map)
          : <String, Object?>{};

      if (profile.mode == AiProfileMode.officialAccount) {
        env
          ..remove('ANTHROPIC_BASE_URL')
          ..remove('ANTHROPIC_AUTH_TOKEN')
          ..remove('ANTHROPIC_API_KEY')
          ..remove('ANTHROPIC_MODEL');
      } else {
        if (profile.baseUrl.trim().isNotEmpty) {
          env['ANTHROPIC_BASE_URL'] = profile.baseUrl.trim();
        } else {
          env.remove('ANTHROPIC_BASE_URL');
        }
        env['ANTHROPIC_AUTH_TOKEN'] = profile.apiKey.trim();
        env.remove('ANTHROPIC_API_KEY');
        if (profile.defaultModel.trim().isNotEmpty) {
          env['ANTHROPIC_MODEL'] = profile.defaultModel.trim();
        } else {
          env.remove('ANTHROPIC_MODEL');
        }
      }
      if (env.isEmpty) {
        afterMap.remove('env');
      } else {
        afterMap['env'] = env;
      }

      const encoder = JsonEncoder.withIndent('  ');
      return (
        preservesOAuth: hasOAuth,
        writes: [
          _PlannedFileWrite(
            file: settingsFile,
            existingContent: exists ? existing : null,
            nextContent: '${encoder.convert(afterMap)}\n',
            beforeRedacted: '${encoder.convert(_redactClaudeMap(beforeMap))}\n',
            afterRedacted: '${encoder.convert(_redactClaudeMap(afterMap))}\n',
          ),
        ],
      );
    }

    // Codex CLI: ~/.codex/config.toml + ~/.codex/auth.json
    final configFile = File('${home.path}$sep.codex${sep}config.toml');
    final authFile = File('${home.path}$sep.codex${sep}auth.json');
    final cfgExists = configFile.existsSync();
    final cfgExisting = cfgExists ? configFile.readAsStringSync() : '';
    final authExists = authFile.existsSync();
    final authExisting = authExists ? authFile.readAsStringSync() : '';
    final authBefore = _decodeJsonObjectOrEmpty(authExisting);
    final authAfter = Map<String, Object?>.from(authBefore);
    final hasOAuth = authBefore['tokens'] != null;

    String cfgNext;
    if (profile.mode == AiProfileMode.officialAccount) {
      cfgNext = _stripAckwrapCodexProvider(cfgExisting);
      if (hasOAuth) {
        authAfter.remove('OPENAI_API_KEY');
      }
    } else {
      cfgNext = _applyAckwrapCodexProvider(
        cfgExisting,
        baseUrl: profile.baseUrl.trim().isEmpty
            ? 'https://api.openai.com/v1'
            : profile.baseUrl.trim(),
        model: profile.defaultModel.trim(),
      );
      authAfter['OPENAI_API_KEY'] = profile.apiKey.trim();
    }

    const encoder = JsonEncoder.withIndent('  ');
    return (
      preservesOAuth: hasOAuth,
      writes: [
        _PlannedFileWrite(
          file: configFile,
          existingContent: cfgExists ? cfgExisting : null,
          nextContent: cfgNext,
          beforeRedacted: cfgExisting,
          afterRedacted: cfgNext,
        ),
        _PlannedFileWrite(
          file: authFile,
          existingContent: authExists ? authExisting : null,
          nextContent: '${encoder.convert(authAfter)}\n',
          beforeRedacted: '${encoder.convert(_redactCodexAuth(authBefore))}\n',
          afterRedacted: '${encoder.convert(_redactCodexAuth(authAfter))}\n',
        ),
      ],
    );
  }

  static Map<String, Object?> _decodeJsonObjectOrEmpty(String raw) {
    if (raw.trim().isEmpty) return <String, Object?>{};
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('Configuration file root must be a JSON object');
    }
    return Map<String, Object?>.from(decoded);
  }

  static Map<String, Object?> _redactClaudeMap(Map<String, Object?> map) {
    final copy = Map<String, Object?>.from(map);
    if (copy['env'] is Map) {
      final env = Map<String, Object?>.from(copy['env'] as Map);
      for (final key in ['ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_API_KEY']) {
        if (env[key] is String) {
          env[key] = maskSecretValue(env[key] as String);
        }
      }
      copy['env'] = env;
    }
    return copy;
  }

  static Map<String, Object?> _redactCodexAuth(Map<String, Object?> map) {
    final copy = Map<String, Object?>.from(map);
    if (copy['OPENAI_API_KEY'] is String) {
      copy['OPENAI_API_KEY'] = maskSecretValue(copy['OPENAI_API_KEY'] as String);
    }
    if (copy['tokens'] != null) {
      copy['tokens'] = '<preserved-oauth-tokens>';
    }
    return copy;
  }

  static String _stripAckwrapCodexProvider(String raw) {
    if (raw.trim().isEmpty) return '';
    final lines = const LineSplitter().convert(raw);
    final kept = <String>[];
    var inSection = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
        if (trimmed == '[model_providers.ackwrap_profile]') {
          inSection = true;
          continue;
        }
        inSection = false;
      }
      if (inSection) continue;
      if (RegExp(r'^model_provider\s*=\s*"ackwrap_profile"').hasMatch(trimmed)) {
        continue;
      }
      kept.add(line);
    }
    while (kept.isNotEmpty && kept.last.trim().isEmpty) {
      kept.removeLast();
    }
    return kept.isEmpty ? '' : '${kept.join('\n')}\n';
  }

  static String _applyAckwrapCodexProvider(
    String raw, {
    required String baseUrl,
    required String model,
  }) {
    final cleaned = _stripAckwrapCodexProvider(raw);
    final lines = cleaned.isEmpty
        ? <String>[]
        : const LineSplitter().convert(cleaned);
    final top = <String>[];
    final tables = <String>[];
    var inTables = false;
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
        inTables = true;
      }
      if (!inTables) {
        if (RegExp(r'^model_provider\s*=').hasMatch(trimmed)) continue;
        if (model.isNotEmpty && RegExp(r'^model\s*=').hasMatch(trimmed)) {
          continue;
        }
        top.add(line);
      } else {
        tables.add(line);
      }
    }
    while (top.isNotEmpty && top.last.trim().isEmpty) {
      top.removeLast();
    }
    top.add('model_provider = "ackwrap_profile"');
    if (model.isNotEmpty) {
      top.add('model = "${_escapeToml(model)}"');
    }
    final section = [
      '[model_providers.ackwrap_profile]',
      'name = "Ackwrap Profile"',
      'base_url = "${_escapeToml(baseUrl)}"',
      'wire_api = "responses"',
    ].join('\n');
    final parts = <String>[
      top.join('\n'),
      if (tables.isNotEmpty) tables.join('\n').trimRight(),
      section,
    ];
    return '${parts.join('\n\n')}\n';
  }

  static String _escapeToml(String v) =>
      v.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

  static String _str(Object? v) => v is String ? v.trim() : '';

  static String _extractTomlTopValue(String text, String key) {
    for (final line in const LineSplitter().convert(text)) {
      final trimmed = line.trim();
      if (trimmed.startsWith('[')) break;
      final m = RegExp('^$key\\s*=\\s*"([^"]*)"').firstMatch(trimmed);
      if (m != null) return m.group(1)!;
    }
    return '';
  }

  static String _extractTomlValue(String text, String key) {
    for (final line in const LineSplitter().convert(text)) {
      final m = RegExp('^$key\\s*=\\s*"([^"]*)"').firstMatch(line.trim());
      if (m != null) return m.group(1)!;
    }
    return '';
  }

  static void _writeWithBackupAndBaselineSync(
    File target, {
    required String? existing,
    required String nextContent,
  }) {
    target.parent.createSync(recursive: true);
    if (existing != null) {
      final baseline = File('${target.path}.ackwrap.baseline.bak');
      if (!baseline.existsSync()) {
        baseline.writeAsStringSync(existing, flush: true);
        _restrictPermissionsSync(baseline);
      }
      final backup = File('${target.path}.ackwrap.bak');
      backup.writeAsStringSync(existing, flush: true);
      _restrictPermissionsSync(backup);
    }
    _atomicReplaceSync(target, nextContent);
  }

  static void _atomicReplaceSync(File target, String content) {
    target.parent.createSync(recursive: true);
    final temp = File(
      '${target.path}.ackwrap.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    temp.writeAsStringSync(content, flush: true);
    _restrictPermissionsSync(temp);
    try {
      temp.renameSync(target.path);
    } on FileSystemException {
      if (target.existsSync()) target.deleteSync();
      temp.renameSync(target.path);
    }
    _restrictPermissionsSync(target);
  }

  static void _restrictPermissionsSync(File file) {
    if (Platform.isWindows) return;
    try {
      Process.runSync('chmod', ['600', file.path]);
    } catch (_) {}
  }

  static Future<({int statusCode, String body})> _defaultHttpProbe(
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      headers.forEach(req.headers.set);
      final res = await req.close().timeout(timeout);
      final body = await res
          .transform(utf8.decoder)
          .take(8)
          .join()
          .timeout(timeout);
      return (statusCode: res.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }
}

class _PlannedFileWrite {
  const _PlannedFileWrite({
    required this.file,
    required this.existingContent,
    required this.nextContent,
    required this.beforeRedacted,
    required this.afterRedacted,
  });

  final File file;
  final String? existingContent;
  final String nextContent;
  final String beforeRedacted;
  final String afterRedacted;
}
