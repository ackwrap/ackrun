import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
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

enum AiProfileValidationCode {
  officialAccount,
  invalidBaseUrl,
  insecureBaseUrl,
  emptyApiKey,
  invalidApiKey,
  httpOk,
  httpRedirect,
  httpError,
  timeout,
  networkError,
}

typedef AiProfileValidationResult = ({
  bool ok,
  int? statusCode,
  int latencyMs,
  AiProfileValidationCode code,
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

  static int _tempSeq = 0;

  static final RegExp _controlCharPattern = RegExp(r'[\x00-\x1F\x7F]');
  static final RegExp _whitespacePattern = RegExp(r'\s');
  static final RegExp _urlCredentialsPattern = RegExp(
    r'([a-zA-Z][a-zA-Z0-9+.-]*://)([^/\s@"\x27]+):([^/\s@"\x27]+)@',
  );
  static final RegExp _bearerTokenPattern = RegExp(
    r'\b(bearer)\s+([^\s"\x27,}]+)',
    caseSensitive: false,
  );
  static const List<String> _sensitiveKeyFragments = [
    'token',
    'key',
    'secret',
    'password',
    'passwd',
    'auth',
    'credential',
    'cookie',
    'header',
    'bearer',
  ];

  static bool containsControlChars(String value) =>
      _controlCharPattern.hasMatch(value);

  static bool isLoopbackHost(String host) {
    final normalized = host.trim().toLowerCase();
    return normalized == 'localhost' ||
        normalized == '127.0.0.1' ||
        normalized == '::1' ||
        normalized == '[::1]';
  }

  /// Validates a profile Base URL:
  /// - Rejects control characters / newlines and whitespace.
  /// - Allows empty string when [allowEmpty] is true.
  /// - Allows `https://` for any host, or `http://` strictly for loopback hosts.
  static AiProfileValidationCode? validateBaseUrl(
    String raw, {
    bool allowEmpty = true,
  }) {
    if (containsControlChars(raw)) {
      return AiProfileValidationCode.invalidBaseUrl;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return allowEmpty ? null : AiProfileValidationCode.invalidBaseUrl;
    }
    if (_whitespacePattern.hasMatch(trimmed)) {
      return AiProfileValidationCode.invalidBaseUrl;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return AiProfileValidationCode.invalidBaseUrl;
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') return null;
    if (scheme == 'http') {
      return isLoopbackHost(uri.host)
          ? null
          : AiProfileValidationCode.insecureBaseUrl;
    }
    return AiProfileValidationCode.invalidBaseUrl;
  }

  static bool isValidBaseUrl(String raw, {bool allowEmpty = true}) =>
      validateBaseUrl(raw, allowEmpty: allowEmpty) == null;

  static bool isValidModelName(String raw) => !containsControlChars(raw);

  static bool isValidApiKey(String raw) => !containsControlChars(raw);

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
      final baseline = _hasBaselineForFile(settingsFile);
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
        _hasBaselineForFile(configFile) || _hasBaselineForFile(authFile);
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
        code: AiProfileValidationCode.officialAccount,
        message: 'official_account',
      );
    }
    final urlIssue = validateBaseUrl(profile.baseUrl, allowEmpty: true);
    if (urlIssue != null) {
      return (
        ok: false,
        statusCode: null,
        latencyMs: 0,
        code: urlIssue,
        message: urlIssue == AiProfileValidationCode.insecureBaseUrl
            ? 'insecure_base_url'
            : 'invalid_base_url',
      );
    }
    if (!isValidApiKey(profile.apiKey)) {
      return (
        ok: false,
        statusCode: null,
        latencyMs: 0,
        code: AiProfileValidationCode.invalidApiKey,
        message: 'invalid_api_key',
      );
    }
    final trimmedKey = profile.apiKey.trim();
    if (trimmedKey.isEmpty) {
      return (
        ok: false,
        statusCode: null,
        latencyMs: 0,
        code: AiProfileValidationCode.emptyApiKey,
        message: 'empty_api_key',
      );
    }
    final trimmedBase = profile.baseUrl.trim();
    final isOfficialEndpoint = trimmedBase.isEmpty;
    final base = isOfficialEndpoint
        ? (profile.cli == AiProfileTargetCli.claudeCode
              ? 'https://api.anthropic.com'
              : 'https://api.openai.com/v1')
        : trimmedBase;
    final parsed = Uri.parse(base);
    final normalizedPath =
        parsed.path.endsWith('/v1') || parsed.path.contains('/v1/')
        ? '${parsed.path.replaceAll(RegExp(r'/+$'), '')}/models'
        : '${parsed.path.replaceAll(RegExp(r'/+$'), '')}/v1/models';
    final probeUri = parsed.replace(path: normalizedPath);
    final headers = switch ((profile.cli, isOfficialEndpoint)) {
      (AiProfileTargetCli.claudeCode, true) => <String, String>{
        'x-api-key': trimmedKey,
        'anthropic-version': '2023-06-01',
      },
      (AiProfileTargetCli.claudeCode, false) => <String, String>{
        'Authorization': 'Bearer $trimmedKey',
        'anthropic-version': '2023-06-01',
      },
      (AiProfileTargetCli.codex, _) => <String, String>{
        'Authorization': 'Bearer $trimmedKey',
      },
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
      final isRedirect = res.statusCode >= 300 && res.statusCode < 400;
      return (
        ok: ok,
        statusCode: res.statusCode,
        latencyMs: watch.elapsedMilliseconds,
        code: ok
            ? AiProfileValidationCode.httpOk
            : isRedirect
            ? AiProfileValidationCode.httpRedirect
            : AiProfileValidationCode.httpError,
        message: 'HTTP ${res.statusCode} · ${watch.elapsedMilliseconds} ms',
      );
    } on TimeoutException {
      watch.stop();
      return (
        ok: false,
        statusCode: null,
        latencyMs: watch.elapsedMilliseconds,
        code: AiProfileValidationCode.timeout,
        message: 'timeout',
      );
    } catch (_) {
      watch.stop();
      return (
        ok: false,
        statusCode: null,
        latencyMs: watch.elapsedMilliseconds,
        code: AiProfileValidationCode.networkError,
        message: 'network_error',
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
    final applied = <(_PlannedFileWrite, File?)>[];
    try {
      for (final w in prepared.writes) {
        final createdBaseline = _writeWithBackupAndBaselineSync(
          w.file,
          existing: w.existingContent,
          nextContent: w.nextContent,
        );
        applied.add((w, createdBaseline));
      }
    } catch (_) {
      for (final (w, createdBaseline) in applied.reversed) {
        try {
          if (w.existingContent != null) {
            _atomicReplaceSync(w.file, w.existingContent!);
          } else if (w.file.existsSync()) {
            w.file.deleteSync();
          }
          if (createdBaseline != null && createdBaseline.existsSync()) {
            createdBaseline.deleteSync();
          }
        } catch (_) {}
      }
      rethrow;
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
      final baseline = _baselineBakFile(file);
      if (baseline.existsSync()) {
        final content = baseline.readAsStringSync();
        _atomicReplaceSync(file, content);
        restoredAny = true;
        continue;
      }
      final absentMarker = _baselineAbsentFile(file);
      if (absentMarker.existsSync()) {
        if (file.existsSync()) {
          file.deleteSync();
        }
        restoredAny = true;
      }
    }
    return restoredAny;
  }

  Future<({bool preservesOAuth, List<_PlannedFileWrite> writes})> _prepareWrites(
    AiApiProfile profile,
  ) async {
    if (profile.mode == AiProfileMode.apiEndpoint) {
      final urlIssue = validateBaseUrl(profile.baseUrl, allowEmpty: true);
      if (urlIssue == AiProfileValidationCode.insecureBaseUrl) {
        throw const FormatException(
          'Plaintext HTTP Base URL is only allowed for loopback hosts',
        );
      }
      if (urlIssue != null) {
        throw const FormatException('Invalid Base URL');
      }
      if (!isValidModelName(profile.defaultModel)) {
        throw const FormatException(
          'Default model contains disallowed control characters',
        );
      }
      if (!isValidApiKey(profile.apiKey)) {
        throw const FormatException(
          'API Key contains disallowed control characters',
        );
      }
    }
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
        final trimmedBase = profile.baseUrl.trim();
        final trimmedKey = profile.apiKey.trim();
        if (trimmedBase.isEmpty) {
          env.remove('ANTHROPIC_BASE_URL');
          env['ANTHROPIC_API_KEY'] = trimmedKey;
          env.remove('ANTHROPIC_AUTH_TOKEN');
        } else {
          env['ANTHROPIC_BASE_URL'] = trimmedBase;
          env['ANTHROPIC_AUTH_TOKEN'] = trimmedKey;
          env.remove('ANTHROPIC_API_KEY');
        }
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
      authAfter.remove('OPENAI_API_KEY');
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
          beforeRedacted: _redactToml(cfgExisting),
          afterRedacted: _redactToml(cfgNext),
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
    final cleaned = _stripBom(raw);
    if (cleaned.trim().isEmpty) return <String, Object?>{};
    final decoded = jsonDecode(cleaned);
    if (decoded is! Map) {
      throw const FormatException('Configuration file root must be a JSON object');
    }
    return Map<String, Object?>.from(decoded);
  }

  static bool _isSensitiveKey(String key) {
    final lower = key.toLowerCase();
    for (final fragment in _sensitiveKeyFragments) {
      if (lower.contains(fragment)) return true;
    }
    return false;
  }

  static String _redactUrlCredentials(String input) => input.replaceAllMapped(
    _urlCredentialsPattern,
    (m) => '${m.group(1)}****@',
  );

  static String _redactInlineSecrets(String input) {
    final withoutCreds = _redactUrlCredentials(input);
    return withoutCreds.replaceAllMapped(
      _bearerTokenPattern,
      (m) => '${m.group(1)} ****',
    );
  }

  static Object? _redactJsonValue(
    Object? value, {
    bool forceMask = false,
    bool preserveTopLevelOAuthTokens = false,
  }) {
    if (value is Map) {
      final result = <String, Object?>{};
      for (final entry in value.entries) {
        final k = entry.key.toString();
        final v = entry.value;
        if (preserveTopLevelOAuthTokens && k == 'tokens' && v != null) {
          result[k] = '<preserved-oauth-tokens>';
          continue;
        }
        final sensitive = forceMask || _isSensitiveKey(k);
        if (sensitive) {
          if (v is String) {
            result[k] = maskSecretValue(v);
          } else if (v is Map || v is List) {
            result[k] = _redactJsonValue(v, forceMask: true);
          } else {
            result[k] = v;
          }
        } else {
          result[k] = _redactJsonValue(v, forceMask: false);
        }
      }
      return result;
    }
    if (value is List) {
      return [
        for (final item in value) _redactJsonValue(item, forceMask: forceMask),
      ];
    }
    if (value is String) {
      return forceMask ? maskSecretValue(value) : _redactInlineSecrets(value);
    }
    return value;
  }

  static Map<String, Object?> _redactClaudeMap(Map<String, Object?> map) =>
      _redactJsonValue(map) as Map<String, Object?>;

  static Map<String, Object?> _redactCodexAuth(Map<String, Object?> map) =>
      _redactJsonValue(map, preserveTopLevelOAuthTokens: true)
          as Map<String, Object?>;

  static bool _isSensitiveTomlSection(List<String> segments) {
    for (final seg in segments) {
      final lower = seg.toLowerCase();
      if (lower.contains('header') ||
          lower.contains('secret') ||
          lower.contains('credential') ||
          lower == 'auth') {
        return true;
      }
    }
    return false;
  }

  static String _redactToml(String raw) {
    final cleaned = _stripBom(raw);
    if (cleaned.trim().isEmpty) return '';
    final lines = const LineSplitter().convert(cleaned);
    final out = <String>[];
    var inSensitiveSection = false;
    for (final line in lines) {
      final header = _parseTomlTableHeader(line);
      if (header != null) {
        inSensitiveSection = _isSensitiveTomlSection(header);
        out.add(_redactInlineSecrets(line));
        continue;
      }
      final kv = _parseTomlKeyValue(line);
      if (kv == null) {
        out.add(_redactInlineSecrets(line));
        continue;
      }
      final keySensitive = inSensitiveSection || _isSensitiveKey(kv.key);
      final rawVal = kv.rawValue;
      final strVal = _parseTomlStringValue(rawVal);
      if (strVal != null) {
        if (keySensitive || _bearerTokenPattern.hasMatch(strVal)) {
          out.add('${kv.prefix}"${_escapeToml(maskSecretValue(strVal))}"');
        } else {
          final redacted = _redactInlineSecrets(strVal);
          if (redacted != strVal) {
            out.add('${kv.prefix}"${_escapeToml(redacted)}"');
          } else {
            out.add(_redactInlineSecrets(line));
          }
        }
        continue;
      }
      if (rawVal.startsWith('{') && rawVal.endsWith('}')) {
        final redactedTable = _redactTomlInlineTable(
          rawVal,
          forceMaskValues: keySensitive,
        );
        out.add('${kv.prefix}$redactedTable');
        continue;
      }
      if (rawVal == 'true' ||
          rawVal == 'false' ||
          num.tryParse(rawVal) != null) {
        out.add(_redactInlineSecrets(line));
        continue;
      }
      if (keySensitive) {
        out.add(_redactQuotedStringsInLine(line, forceMask: true));
      } else {
        out.add(_redactInlineSecrets(line));
      }
    }
    return '${out.join('\n')}\n';
  }

  static String _redactTomlInlineTable(
    String table, {
    required bool forceMaskValues,
  }) {
    final inner = table.substring(1, table.length - 1);
    final entries = _splitTopLevel(inner, ',');
    final rebuilt = <String>[];
    for (final entry in entries) {
      final trimmed = entry.trim();
      if (trimmed.isEmpty) continue;
      final eqIdx = _findOutsideQuotes(trimmed, '=');
      if (eqIdx <= 0) {
        rebuilt.add(_redactInlineSecrets(trimmed));
        continue;
      }
      final rawKey = trimmed.substring(0, eqIdx).trim();
      final unquotedKey = _unquoteTomlKey(rawKey) ?? rawKey;
      final rawVal = trimmed.substring(eqIdx + 1).trim();
      final strVal = _parseTomlStringValue(rawVal);
      final sensitive = forceMaskValues || _isSensitiveKey(unquotedKey);
      if (strVal != null) {
        final masked = (sensitive || _bearerTokenPattern.hasMatch(strVal))
            ? maskSecretValue(strVal)
            : _redactInlineSecrets(strVal);
        rebuilt.add('$rawKey = "${_escapeToml(masked)}"');
      } else if (rawVal.startsWith('{') && rawVal.endsWith('}')) {
        rebuilt.add(
          '$rawKey = ${_redactTomlInlineTable(rawVal, forceMaskValues: sensitive)}',
        );
      } else {
        rebuilt.add('$rawKey = ${_redactInlineSecrets(rawVal)}');
      }
    }
    return '{ ${rebuilt.join(', ')} }';
  }

  static String _redactQuotedStringsInLine(
    String line, {
    required bool forceMask,
  }) {
    final eqIdx = _findOutsideQuotes(line, '=');
    if (eqIdx < 0) return _redactInlineSecrets(line);
    final prefix = line.substring(0, eqIdx + 1);
    final rest = line.substring(eqIdx + 1);
    final redacted = rest.replaceAllMapped(
      RegExp(r'"((?:[^"\\]|\\.)*)"|' "'" r"([^']*)'"),
      (m) {
        final raw = m.group(1) ?? m.group(2) ?? '';
        final masked = forceMask
            ? maskSecretValue(raw)
            : _redactInlineSecrets(raw);
        return '"${_escapeToml(masked)}"';
      },
    );
    return '$prefix${_redactInlineSecrets(redacted)}';
  }

  static String _stripBom(String raw) =>
      raw.startsWith('\uFEFF') ? raw.substring(1) : raw;

  static String _stripTomlInlineComment(String line) {
    var inDouble = false;
    var inSingle = false;
    var escaped = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (inDouble) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inDouble = false;
        }
      } else if (inSingle) {
        if (ch == "'") {
          inSingle = false;
        }
      } else {
        if (ch == '"') {
          inDouble = true;
        } else if (ch == "'") {
          inSingle = true;
        } else if (ch == '#') {
          return line.substring(0, i).trim();
        }
      }
    }
    return line.trim();
  }

  static int _findOutsideQuotes(String text, String target) {
    var inDouble = false;
    var inSingle = false;
    var escaped = false;
    var braceDepth = 0;
    var bracketDepth = 0;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inDouble) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inDouble = false;
        }
      } else if (inSingle) {
        if (ch == "'") {
          inSingle = false;
        }
      } else {
        if (ch == '"') {
          inDouble = true;
        } else if (ch == "'") {
          inSingle = true;
        } else if (ch == '{') {
          braceDepth++;
        } else if (ch == '}') {
          if (braceDepth > 0) braceDepth--;
        } else if (ch == '[') {
          bracketDepth++;
        } else if (ch == ']') {
          if (bracketDepth > 0) bracketDepth--;
        } else if (braceDepth == 0 && bracketDepth == 0 && ch == target) {
          return i;
        }
      }
    }
    return -1;
  }

  static List<String> _splitTopLevel(String text, String delimiter) {
    final parts = <String>[];
    var start = 0;
    var inDouble = false;
    var inSingle = false;
    var escaped = false;
    var braceDepth = 0;
    var bracketDepth = 0;
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inDouble) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inDouble = false;
        }
      } else if (inSingle) {
        if (ch == "'") {
          inSingle = false;
        }
      } else {
        if (ch == '"') {
          inDouble = true;
        } else if (ch == "'") {
          inSingle = true;
        } else if (ch == '{') {
          braceDepth++;
        } else if (ch == '}') {
          if (braceDepth > 0) braceDepth--;
        } else if (ch == '[') {
          bracketDepth++;
        } else if (ch == ']') {
          if (bracketDepth > 0) bracketDepth--;
        } else if (braceDepth == 0 && bracketDepth == 0 && ch == delimiter) {
          parts.add(text.substring(start, i));
          start = i + 1;
        }
      }
    }
    parts.add(text.substring(start));
    return parts;
  }

  static List<String>? _parseTomlDottedKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final segments = <String>[];
    var i = 0;
    final len = trimmed.length;
    while (i < len) {
      while (i < len && (trimmed[i] == ' ' || trimmed[i] == '\t')) {
        i++;
      }
      if (i >= len) return null;
      final ch = trimmed[i];
      if (ch == '"') {
        i++;
        final buf = StringBuffer();
        var closed = false;
        while (i < len) {
          final c = trimmed[i++];
          if (c == r'\') {
            if (i >= len) return null;
            final next = trimmed[i++];
            switch (next) {
              case '"':
                buf.write('"');
              case r'\':
                buf.write(r'\');
              case 'n':
                buf.write('\n');
              case 'r':
                buf.write('\r');
              case 't':
                buf.write('\t');
              default:
                buf.write(next);
            }
          } else if (c == '"') {
            closed = true;
            break;
          } else {
            buf.write(c);
          }
        }
        if (!closed) return null;
        segments.add(buf.toString());
      } else if (ch == "'") {
        i++;
        final start = i;
        while (i < len && trimmed[i] != "'") {
          i++;
        }
        if (i >= len) return null;
        segments.add(trimmed.substring(start, i));
        i++; // closing single quote
      } else {
        final start = i;
        while (i < len &&
            RegExp(r'[A-Za-z0-9_-]').hasMatch(trimmed[i])) {
          i++;
        }
        if (i == start) return null;
        segments.add(trimmed.substring(start, i));
      }
      while (i < len && (trimmed[i] == ' ' || trimmed[i] == '\t')) {
        i++;
      }
      if (i < len) {
        if (trimmed[i] != '.') return null;
        i++;
        if (i >= len) return null;
      }
    }
    return segments.isEmpty ? null : segments;
  }

  static List<String>? _parseTomlTableHeader(String line) {
    final cleaned = _stripTomlInlineComment(_stripBom(line));
    if (cleaned.length < 2 || !cleaned.startsWith('[')) return null;
    if (cleaned.startsWith('[[') && cleaned.endsWith(']]') && cleaned.length >= 4) {
      return _parseTomlDottedKey(cleaned.substring(2, cleaned.length - 2));
    }
    if (cleaned.startsWith('[') && cleaned.endsWith(']')) {
      return _parseTomlDottedKey(cleaned.substring(1, cleaned.length - 1));
    }
    return null;
  }

  static bool _isAckwrapProviderHeader(List<String> segments) =>
      segments.length >= 2 &&
      segments[0] == 'model_providers' &&
      segments[1] == 'ackwrap_profile';

  static String? _unquoteTomlKey(String rawKey) {
    final parsed = _parseTomlDottedKey(rawKey);
    if (parsed == null || parsed.length != 1) return null;
    return parsed.first;
  }

  static ({String key, String rawValue, String prefix})? _parseTomlKeyValue(
    String line,
  ) {
    final noBom = _stripBom(line);
    final cleaned = _stripTomlInlineComment(noBom);
    if (cleaned.isEmpty || cleaned.startsWith('[')) return null;
    final eqIdx = _findOutsideQuotes(cleaned, '=');
    if (eqIdx <= 0) return null;
    final rawKey = cleaned.substring(0, eqIdx).trim();
    final key = _unquoteTomlKey(rawKey);
    if (key == null) return null;
    final rawValue = cleaned.substring(eqIdx + 1).trim();
    final origEqIdx = _findOutsideQuotes(noBom, '=');
    final prefix = origEqIdx > 0
        ? '${noBom.substring(0, origEqIdx).trimRight()} = '
        : '$rawKey = ';
    return (key: key, rawValue: rawValue, prefix: prefix);
  }

  static String? _parseTomlStringValue(String rawValue) {
    if (rawValue.length >= 2 &&
        rawValue.startsWith('"') &&
        rawValue.endsWith('"')) {
      final buf = StringBuffer();
      var i = 1;
      final end = rawValue.length - 1;
      while (i < end) {
        final ch = rawValue[i++];
        if (ch == r'\') {
          if (i >= end) return null;
          final next = rawValue[i++];
          switch (next) {
            case '"':
              buf.write('"');
            case r'\':
              buf.write(r'\');
            case 'n':
              buf.write('\n');
            case 'r':
              buf.write('\r');
            case 't':
              buf.write('\t');
            default:
              buf.write(next);
          }
        } else if (ch == '"') {
          return null;
        } else {
          buf.write(ch);
        }
      }
      return buf.toString();
    }
    if (rawValue.length >= 2 &&
        rawValue.startsWith("'") &&
        rawValue.endsWith("'")) {
      final inner = rawValue.substring(1, rawValue.length - 1);
      if (inner.contains("'")) return null;
      return inner;
    }
    return null;
  }

  static String _stripAckwrapCodexProvider(String raw) {
    final cleanRaw = _stripBom(raw);
    if (cleanRaw.trim().isEmpty) return '';
    final lines = const LineSplitter().convert(cleanRaw);
    final kept = <String>[];
    var inTables = false;
    var inSection = false;
    for (final line in lines) {
      final header = _parseTomlTableHeader(line);
      if (header != null) {
        inTables = true;
        if (_isAckwrapProviderHeader(header)) {
          inSection = true;
          continue;
        }
        inSection = false;
      }
      if (inSection) continue;
      if (!inTables) {
        final kv = _parseTomlKeyValue(line);
        if (kv != null &&
            kv.key == 'model_provider' &&
            _parseTomlStringValue(kv.rawValue) == 'ackwrap_profile') {
          continue;
        }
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
      if (_parseTomlTableHeader(line) != null) {
        inTables = true;
      }
      if (!inTables) {
        final kv = _parseTomlKeyValue(line);
        if (kv != null) {
          if (kv.key == 'model_provider') continue;
          if (model.isNotEmpty && kv.key == 'model') continue;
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
      'requires_openai_auth = true',
    ].join('\n');
    final parts = <String>[
      top.join('\n'),
      if (tables.isNotEmpty) tables.join('\n').trimRight(),
      section,
    ];
    return '${parts.join('\n\n')}\n';
  }

  static String _escapeToml(String v) {
    final buf = StringBuffer();
    for (final rune in v.runes) {
      switch (rune) {
        case 0x5C:
          buf.write(r'\\');
        case 0x22:
          buf.write(r'\"');
        case 0x0A:
          buf.write(r'\n');
        case 0x0D:
          buf.write(r'\r');
        case 0x09:
          buf.write(r'\t');
        default:
          if (rune < 0x20 || rune == 0x7F) {
            continue;
          }
          buf.writeCharCode(rune);
      }
    }
    return buf.toString();
  }

  static String _str(Object? v) => v is String ? v.trim() : '';

  static String _extractTomlTopValue(String text, String key) {
    final cleanText = _stripBom(text);
    for (final line in const LineSplitter().convert(cleanText)) {
      if (_parseTomlTableHeader(line) != null) break;
      final kv = _parseTomlKeyValue(line);
      if (kv != null && kv.key == key) {
        final value = _parseTomlStringValue(kv.rawValue);
        if (value != null) return value;
      }
    }
    return '';
  }

  static String _extractTomlValue(String text, String key) {
    final cleanText = _stripBom(text);
    final activeProvider = _extractTomlTopValue(cleanText, 'model_provider');
    if (activeProvider.isEmpty) {
      return _extractTomlTopValue(cleanText, key);
    }
    var inActiveProvider = false;
    for (final line in const LineSplitter().convert(cleanText)) {
      final header = _parseTomlTableHeader(line);
      if (header != null) {
        inActiveProvider =
            header.length == 2 &&
            header[0] == 'model_providers' &&
            header[1] == activeProvider;
        continue;
      }
      if (!inActiveProvider) continue;
      final kv = _parseTomlKeyValue(line);
      if (kv != null && kv.key == key) {
        final value = _parseTomlStringValue(kv.rawValue);
        if (value != null) return value;
      }
    }
    return '';
  }

  static File _baselineBakFile(File target) =>
      File('${target.path}.ackwrap.baseline.bak');

  static File _baselineAbsentFile(File target) =>
      File('${target.path}.ackwrap.baseline.absent');

  static bool _hasBaselineForFile(File target) =>
      _baselineBakFile(target).existsSync() ||
      _baselineAbsentFile(target).existsSync();

  /// Writes [nextContent] to [target] atomically, recording a one-time baseline
  /// (either `.ackwrap.baseline.bak` or `.ackwrap.baseline.absent`) and a latest
  /// `.ackwrap.bak` backup. Returns the newly created baseline file if one was
  /// created during this call (so a multi-file rollback can remove it).
  static File? _writeWithBackupAndBaselineSync(
    File target, {
    required String? existing,
    required String nextContent,
  }) {
    target.parent.createSync(recursive: true);
    File? createdBaseline;
    if (!_hasBaselineForFile(target)) {
      if (existing != null) {
        final baseline = _baselineBakFile(target);
        _atomicReplaceSync(baseline, existing);
        createdBaseline = baseline;
      } else {
        final absent = _baselineAbsentFile(target);
        _atomicReplaceSync(absent, 'absent\n');
        createdBaseline = absent;
      }
    }
    if (existing != null) {
      final backup = File('${target.path}.ackwrap.bak');
      _atomicReplaceSync(backup, existing);
    }
    _atomicReplaceSync(target, nextContent);
    return createdBaseline;
  }

  static void _atomicReplaceSync(File target, String content) {
    target.parent.createSync(recursive: true);
    final seq = _tempSeq++;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final temp = File('${target.path}.ackwrap.$stamp.$seq.tmp');
    try {
      if (!Platform.isWindows) {
        temp.createSync(exclusive: true);
        _restrictPermissionsSync(temp);
        temp.writeAsStringSync(content, mode: FileMode.writeOnly, flush: true);
      } else {
        temp.writeAsStringSync(content, flush: true);
      }
      try {
        temp.renameSync(target.path);
      } on FileSystemException {
        if (!target.existsSync()) rethrow;
        final prevPath = '${target.path}.ackwrap.$stamp.$seq.prev';
        final movedTarget = target.renameSync(prevPath);
        try {
          temp.renameSync(target.path);
        } catch (_) {
          if (movedTarget.existsSync() && !target.existsSync()) {
            try {
              movedTarget.renameSync(target.path);
            } catch (_) {}
          }
          rethrow;
        }
        if (movedTarget.existsSync()) {
          try {
            movedTarget.deleteSync();
          } catch (_) {}
        }
      }
      _restrictPermissionsSync(target);
    } finally {
      if (temp.existsSync()) {
        try {
          temp.deleteSync();
        } catch (_) {}
      }
    }
  }

  static bool _restrictPermissionsSync(File file) {
    if (Platform.isWindows) return true;
    try {
      final result = Process.runSync('chmod', ['600', file.path]);
      if (result.exitCode != 0) {
        developer.log(
          'chmod 600 failed for ${file.path} (exit ${result.exitCode})',
          name: 'AiProfileManager',
        );
        return false;
      }
      return true;
    } catch (error) {
      developer.log(
        'chmod 600 threw for ${file.path}: $error',
        name: 'AiProfileManager',
      );
      return false;
    }
  }

  static Future<({int statusCode, String body})> _defaultHttpProbe(
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.followRedirects = false;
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
