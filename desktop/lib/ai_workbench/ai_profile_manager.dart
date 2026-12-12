import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:toml/toml.dart';

import '../codex_toml.dart';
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

typedef AiHttpProbe = Future<({int statusCode, String body})> Function(
  Uri uri,
  Map<String, String> headers,
  Duration timeout,
);

class AiProfileRestoreConflict implements Exception {
  const AiProfileRestoreConflict();
}

typedef _FileChange = ({File file, String? before, String? after});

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
      final settingsText = _readRegularOrNull(settingsFile);
      final exists = settingsText != null;
      final baseline = _hasBaselineForFile(settingsFile);
      final hasOAuth = _hasClaudeOAuth(oauthFile);
      var baseUrl = '';
      var maskedKey = '';
      var model = '';
      if (settingsText != null) {
        try {
          final raw = jsonDecode(settingsText);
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
    final configText = _readRegularOrNull(configFile);
    final exists = configText != null;
    final baseline =
        _hasBaselineForFile(configFile) || _hasBaselineForFile(authFile);
    var hasOAuth = false;
    var maskedKey = '';
    final authText = _readRegularOrNull(authFile);
    if (authText != null) {
      try {
        final raw = jsonDecode(authText);
        if (raw is Map) {
          hasOAuth = raw['tokens'] != null;
          maskedKey = maskSecretValue(_str(raw['OPENAI_API_KEY']));
        }
      } catch (_) {}
    }
    var baseUrl = '';
    var model = '';
    if (configText != null) {
      try {
        final values = CodexToml.parse(configText).values;
        final provider = _str(values['model_provider']);
        final providers = values['model_providers'];
        if (provider.isEmpty) {
          baseUrl = _str(values['base_url']);
        } else if (providers is Map && providers[provider] is Map) {
          baseUrl = _str(providers[provider]['base_url']);
        }
        model = _str(values['model']);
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
      throw const FormatException(
        'API Key is required for API endpoint profile',
      );
    }
    final prepared = await _prepareWrites(profile);
    final changes = <_FileChange>[];
    for (final w in prepared.writes) {
      final file = w.file;
      final existing = w.existingContent;
      _planBaseline(w, changes);
      if (existing != null) {
        final backup = File('${file.path}.ackwrap.bak');
        changes.add((
          file: backup,
          before: _readOptional(backup),
          after: existing,
        ));
      }
      changes.add((file: file, before: existing, after: w.nextContent));
    }
    _commitChanges(changes);
  }

  static void _planBaseline(_PlannedFileWrite write, List<_FileChange> changes) {
    final file = write.file;
    final existing = write.existingContent;
    final stamp = _baselineStampFile(file);
    final previousStamp = _readOptional(stamp);
    final String? original;
    if (!_hasBaselineForFile(file)) {
      original = existing;
      changes.add((
        file: existing == null
            ? _baselineAbsentFile(file)
            : _baselineBakFile(file),
        before: null,
        after: existing ?? 'absent\n',
      ));
    } else {
      try {
        original = _readBaseline(file);
      } on AiProfileRestoreConflict {
        // Ambiguous metadata must not be replaced or prevent profile switches.
        return;
      }
      if (original != existing &&
          !_matchesBaseline(file, original, existing, previousStamp)) {
        return;
      }
    }
    changes.add((
      file: stamp,
      before: previousStamp,
      after: _fingerprint(original, write.nextContent),
    ));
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
    if (!targets.any(_hasBaselineForFile)) return false;
    final changes = <_FileChange>[];
    for (final file in targets) {
      final original = _readBaseline(file);
      final current = _readOptional(file);
      final stampFile = _baselineStampFile(file);
      final stamp = _readOptional(stampFile);
      if (!_matchesBaseline(file, original, current, stamp)) {
        throw const AiProfileRestoreConflict();
      }
      changes.add((file: file, before: current, after: original));
      changes.add((
        file: stampFile,
        before: stamp,
        after: _fingerprint(original, original),
      ));
    }
    _commitChanges(changes);
    return true;
  }

  Future<({bool preservesOAuth, List<_PlannedFileWrite> writes})>
  _prepareWrites(AiApiProfile profile) async {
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
      final hasOAuth = _hasClaudeOAuth(oauthFile);
      final existing = _readOptional(settingsFile);
      final beforeMap = _decodeJsonObjectOrEmpty(existing ?? '');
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
            existingContent: existing,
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
    final cfgExisting = _readOptional(configFile);
    final authExisting = _readOptional(authFile);
    final authBefore = _decodeJsonObjectOrEmpty(authExisting ?? '');
    final authAfter = Map<String, Object?>.from(authBefore);
    final hasOAuth = authBefore['tokens'] != null;

    final config = CodexToml.parse(cfgExisting ?? '');
    final String cfgNext;
    if (profile.mode == AiProfileMode.officialAccount) {
      cfgNext = config.replaceSection(
        'model_providers',
        'ackwrap_profile',
        topLevel: {
          if (config.values['model_provider'] == 'ackwrap_profile')
            'model_provider': null,
        },
      );
      authAfter.remove('OPENAI_API_KEY');
    } else {
      final base = profile.baseUrl.trim();
      final model = profile.defaultModel.trim();
      cfgNext = config.replaceSection(
        'model_providers',
        'ackwrap_profile',
        topLevel: {
          'model_provider': '"ackwrap_profile"',
          if (model.isNotEmpty) 'model': jsonEncode(model),
        },
        section: [
          '[model_providers.ackwrap_profile]',
          'name = "Ackwrap Profile"',
          'base_url = ${jsonEncode(base.isEmpty ? 'https://api.openai.com/v1' : base)}',
          'wire_api = "responses"',
          'requires_openai_auth = true',
        ].join('\n'),
      );
      authAfter['OPENAI_API_KEY'] = profile.apiKey.trim();
    }

    const encoder = JsonEncoder.withIndent('  ');
    return (
      preservesOAuth: hasOAuth,
      writes: [
        _PlannedFileWrite(
          file: configFile,
          existingContent: cfgExisting,
          nextContent: cfgNext,
          beforeRedacted: _redactToml(config),
          afterRedacted: _redactToml(CodexToml.parse(cfgNext)),
        ),
        _PlannedFileWrite(
          file: authFile,
          existingContent: authExisting,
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

  static String _redactToml(CodexToml doc) =>
      TomlDocument.fromMap(_redactJsonValue(doc.values) as Map).toString();

  static String _stripBom(String raw) =>
      raw.startsWith('\uFEFF') ? raw.substring(1) : raw;

  static String _str(Object? v) => v is String ? v.trim() : '';

  static File _baselineBakFile(File target) =>
      File('${target.path}.ackwrap.baseline.bak');

  static File _baselineAbsentFile(File target) =>
      File('${target.path}.ackwrap.baseline.absent');

  static bool _hasBaselineForFile(File target) =>
      _baselineBakFile(target).existsSync() ||
      _baselineAbsentFile(target).existsSync() ||
      _baselineStampFile(target).existsSync();

  static File _baselineStampFile(File target) =>
      File('${target.path}.ackwrap.baseline.sha256');

  static String _fingerprint(String? original, String? applied) =>
      sha256.convert(utf8.encode(jsonEncode([original, applied]))).toString();

  // Older releases wrote a baseline but no fingerprint. Only migrate if the
  // differences are confined to the CLI fields the workbench used to edit.
  static bool _matchesBaseline(
    File file,
    String? original,
    String? current,
    String? stamp,
  ) {
    if (stamp != null) return stamp == _fingerprint(original, current);
    if (original == current) return true;
    if (current == null) return false;
    try {
      if (file.path.endsWith('config.toml')) {
        final before = CodexToml.parse(original ?? '');
        final after = CodexToml.parse(current);
        final provider = after.values['model_provider'];
        if (provider != null &&
            provider != 'ackwrap_profile' &&
            provider != before.values['model_provider']) {
          return false;
        }
        final providers = after.values['model_providers'];
        if (providers is Map && providers.containsKey('ackwrap_profile')) {
          final managed = providers['ackwrap_profile'];
          const managedKeys = {
            'name',
            'base_url',
            'wire_api',
            'requires_openai_auth',
          };
          if (managed is! Map ||
              managed.keys.any((key) => !managedKeys.contains(key))) {
            return false;
          }
        }
        String unmanaged(CodexToml doc) => doc
            .replaceSection(
              'model_providers',
              'ackwrap_profile',
              topLevel: const {'model': null, 'model_provider': null},
              ignoreBlankLines: true,
            )
            .replaceAll('\r\n', '\n')
            .trim();
        return unmanaged(before) == unmanaged(after);
      }

      String unmanaged(String? raw) {
        final map = _decodeJsonObjectOrEmpty(raw ?? '');
        if (file.path.endsWith('auth.json')) {
          map.remove('OPENAI_API_KEY');
        } else if (map['env'] case final Map env) {
          env
            ..remove('ANTHROPIC_BASE_URL')
            ..remove('ANTHROPIC_AUTH_TOKEN')
            ..remove('ANTHROPIC_API_KEY')
            ..remove('ANTHROPIC_MODEL');
          if (env.isEmpty) map.remove('env');
        }
        return jsonEncode(map);
      }

      return unmanaged(original) == unmanaged(current);
    } on FormatException {
      return false;
    }
  }

  static bool _hasClaudeOAuth(File file) {
    final text = _readRegularOrNull(file);
    if (text == null) return false;
    try {
      final raw = jsonDecode(text);
      return raw is Map && raw['oauthAccount'] != null;
    } on FormatException {
      return false;
    }
  }

  static String? _readRegularOrNull(File file) {
    try {
      return _readOptional(file);
    } on FileSystemException {
      return null;
    }
  }

  static String? _readOptional(File file) {
    final kind = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (kind == FileSystemEntityType.notFound) return null;
    if (kind != FileSystemEntityType.file) {
      throw const FileSystemException('Expected a regular configuration file');
    }
    return file.readAsStringSync();
  }

  static String? _readBaseline(File file) {
    final backup = _readOptional(_baselineBakFile(file));
    final marker = _readOptional(_baselineAbsentFile(file));
    if (backup != null && marker == null) return backup;
    if (backup == null && (marker == 'absent\n' || marker == 'absent\r\n')) {
      return null;
    }
    throw const AiProfileRestoreConflict();
  }

  static void _replaceOrDelete(File file, String? content) {
    if (content == null) {
      file.deleteSync();
    } else {
      _atomicReplaceSync(file, content);
    }
  }

  // Backups, absence markers and fingerprints participate in the same rollback
  // as the live files. Check for concurrent changes again before each write.
  static void _commitChanges(List<_FileChange> changes) {
    final applied = <_FileChange>[];
    try {
      for (final change in changes) {
        if (_readOptional(change.file) != change.before) {
          throw const AiProfileRestoreConflict();
        }
        if (change.before == change.after) continue;
        _replaceOrDelete(change.file, change.after);
        applied.add(change);
      }
    } catch (_) {
      var incomplete = false;
      for (final change in applied.reversed) {
        try {
          if (_readOptional(change.file) != change.after) {
            incomplete = true;
            continue;
          }
          _replaceOrDelete(change.file, change.before);
        } catch (_) {
          incomplete = true;
        }
      }
      if (incomplete) {
        throw const FileSystemException(
          'Could not roll back all profile files',
        );
      }
      rethrow;
    }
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
