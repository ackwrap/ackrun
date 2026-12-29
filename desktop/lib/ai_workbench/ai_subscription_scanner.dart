import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../codex_toml.dart';
import 'ai_provider_presets.dart';
import 'jsonc_editor.dart';

/// Redacted preview metadata for a locally logged-in CLI subscription.
/// The raw credential payload is write-only and never rendered in UI or logs.
class AiDiscoveredSubscription {
  const AiDiscoveredSubscription({
    required this.sourceId,
    required this.kind,
    required this.displayName,
    required this.accountName,
    required this.accountHint,
    required this.configPath,
    required this.suggestedProviderName,
    required this.suggestedProtocol,
    required this.suggestedBaseUrl,
    required this.secretPayload,
    this.expiresAt = 0,
    this.suggestedModels = const [],
  });

  final String sourceId;
  final String kind;
  final String displayName;
  final String accountName;
  final String accountHint;
  final String configPath;
  final String suggestedProviderName;
  final String suggestedProtocol;
  final String suggestedBaseUrl;
  final String secretPayload;
  final int expiresAt;
  final List<String> suggestedModels;

  bool get expired =>
      expiresAt > 0 && expiresAt <= DateTime.now().millisecondsSinceEpoch;
}

String _text(Object? value) => value is String ? value.trim() : '';

int _expiry(Object? value) {
  final n = value is num ? value.toInt() : int.tryParse(_text(value)) ?? 0;
  return n > 0 && n < 100000000000 ? n * 1000 : n;
}

String _resolveHomeDir(Directory? override) {
  if (override != null) return override.path;
  final env = Platform.environment;
  return env['USERPROFILE'] ?? env['HOME'] ?? '';
}

String _redactEmail(String email) {
  final parts = email.trim().split('@');
  if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) return '';
  final local = parts[0];
  final shown = local.length <= 2 ? local[0] : local.substring(0, 2);
  return '$shown***@${parts[1]}';
}

Map<String, dynamic>? _decodeJwtPayload(String jwt) {
  final parts = jwt.split('.');
  if (parts.length < 2) return null;
  try {
    final normalized = base64Url.normalize(parts[1]);
    final decoded = utf8.decode(base64Url.decode(normalized));
    final parsed = jsonDecode(decoded);
    return parsed is Map ? Map<String, dynamic>.from(parsed) : null;
  } catch (_) {
    return null;
  }
}

String _joinPath(String root, List<String> segments) {
  final sep = Platform.pathSeparator;
  final base = root.endsWith('/') || root.endsWith('\\')
      ? root.substring(0, root.length - 1)
      : root;
  return [base, ...segments].join(sep);
}

Map<String, dynamic>? _readJsonFile(String path, {int limit = 512 * 1024}) {
  try {
    final f = File(path);
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final stat = f.statSync();
    if (stat.size <= 0 || stat.size > limit) return null;
    final raw = f.readAsStringSync();
    final decoded = path.endsWith('.jsonc')
        ? JsoncEditor.parseObjectOrEmpty(raw)
        : jsonDecode(raw);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } catch (_) {
    return null;
  }
}

Future<List<AiDiscoveredSubscription>> readLocalAccounts(Directory home) =>
    Isolate.run(() => scanLocalSubscriptions(homeDirectoryOverride: home));

bool _officialCodexKey(String home) {
  final file = File(_joinPath(home, ['.codex', 'config.toml']));
  try {
    if (!file.existsSync()) return true;
    if (file.lengthSync() > 512 * 1024) return false;
    final values = CodexToml.parse(file.readAsStringSync()).values;
    final provider = _text(values['model_provider']);
    if (provider.isNotEmpty && provider != 'openai') return false;
    final providers = values['model_providers'];
    if (providers is Map && providers.containsKey('openai')) return false;
    return [
      '',
      'https://api.openai.com',
      'https://api.openai.com/v1',
    ].contains(_text(values['base_url']).replaceFirst(RegExp(r'/+$'), ''));
  } catch (_) {
    return false;
  }
}

/// Scans standard local CLI credential files ONLY when explicitly invoked by
/// the user. Returns redacted metadata suitable for preview before import.
List<AiDiscoveredSubscription> scanLocalSubscriptions({
  Directory? homeDirectoryOverride,
}) {
  final home = _resolveHomeDir(homeDirectoryOverride);
  if (home.isEmpty) return const [];

  final found = <AiDiscoveredSubscription>[];

  // 1. Codex CLI (~/.codex/auth.json)
  final codexPath = _joinPath(home, ['.codex', 'auth.json']);
  final codexJson = _readJsonFile(codexPath);
  if (codexJson != null) {
    final tokens = codexJson['tokens'] is Map
        ? Map<String, dynamic>.from(codexJson['tokens'] as Map)
        : const <String, dynamic>{};
    final access = _text(tokens['access_token']);
    final apiKey = _text(codexJson['OPENAI_API_KEY']);
    final acctId = _text(tokens['account_id']);
    final idToken = _text(tokens['id_token']);
    final tokenToUse = access.isNotEmpty ? access : apiKey;
    if (access.isNotEmpty || (apiKey.isNotEmpty && _officialCodexKey(home))) {
      final claims = _decodeJwtPayload(idToken.isNotEmpty ? idToken : access);
      final email = _redactEmail(_text(claims?['email']));
      final authClaim = claims?['https://api.openai.com/auth'] is Map
          ? Map<String, dynamic>.from(
              claims!['https://api.openai.com/auth'] as Map,
            )
          : const <String, dynamic>{};
      final plan = _text(authClaim['chatgpt_plan_type']);
      // The ID token describes the profile, not the credential being used.
      final expires = _expiry(_decodeJwtPayload(access)?['exp']);
      final cache = _readJsonFile(
        _joinPath(home, ['.codex', 'models_cache.json']),
        limit: 8 << 20,
      );
      final models = <String>{};
      if (cache?['models'] case final List entries) {
        for (final row in entries.whereType<Map>()) {
          final id = _text(row['slug']);
          if (id.isNotEmpty &&
              row['visibility'] != 'hide' &&
              row['visibility'] != 'hidden') {
            models.add(id);
          }
        }
      }
      final hintParts = <String>[
        if (plan.isNotEmpty) plan,
        if (email.isNotEmpty) email,
      ];
      final secretPayload = access.isNotEmpty && acctId.isNotEmpty
          ? jsonEncode({'access_token': access, 'account_id': acctId})
          : tokenToUse;
      found.add(
        AiDiscoveredSubscription(
          sourceId: 'codex',
          kind: access.isEmpty ? 'api_key' : 'cli_codex',
          displayName: access.isEmpty ? 'Codex CLI' : 'Codex CLI (ChatGPT)',
          accountName: plan.isNotEmpty ? 'Codex ($plan)' : 'Codex CLI',
          accountHint: hintParts.join(' · '),
          configPath: codexPath,
          suggestedProviderName: 'OpenAI',
          suggestedProtocol: 'openai',
          suggestedBaseUrl: 'https://api.openai.com/v1',
          secretPayload: secretPayload,
          expiresAt: expires,
          suggestedModels: models.take(128).toList(),
        ),
      );
    }
  }

  // 2. Claude Code (~/.claude/.credentials.json)
  final settingsPath = _joinPath(home, ['.claude', 'settings.json']);
  final env = _readJsonFile(settingsPath)?['env'];
  final official =
      env is Map &&
      [
        '',
        'https://api.anthropic.com',
        'https://api.anthropic.com/v1',
      ].contains(
        _text(env['ANTHROPIC_BASE_URL']).replaceFirst(RegExp(r'/+$'), ''),
      );
  final model = official ? _text(env['ANTHROPIC_MODEL']) : '';
  final key = official ? _text(env['ANTHROPIC_API_KEY']) : '';
  if (key.isNotEmpty && !key.contains(r'$')) {
    found.add(
      AiDiscoveredSubscription(
        sourceId: 'claude-api',
        kind: 'api_key',
        displayName: 'Claude Code',
        accountName: 'Claude Code',
        accountHint: '',
        configPath: settingsPath,
        suggestedProviderName: 'Anthropic',
        suggestedProtocol: 'anthropic',
        suggestedBaseUrl: 'https://api.anthropic.com/v1',
        suggestedModels: [if (model.isNotEmpty) model],
        secretPayload: key,
      ),
    );
  }
  final claudePath = _joinPath(home, ['.claude', '.credentials.json']);
  final claudeJson = _readJsonFile(claudePath);
  if (claudeJson != null) {
    final oauth = claudeJson['claudeAiOauth'] is Map
        ? Map<String, dynamic>.from(claudeJson['claudeAiOauth'] as Map)
        : const <String, dynamic>{};
    final access = _text(oauth['accessToken']);
    if (access.isNotEmpty) {
      final subType = _text(oauth['subscriptionType']);
      final expMs = _expiry(oauth['expiresAt']);
      found.add(
        AiDiscoveredSubscription(
          sourceId: 'claude',
          kind: 'cli_claude',
          displayName: 'Claude Code',
          accountName: subType.isNotEmpty
              ? 'Claude ($subType)'
              : 'Claude Subscription',
          accountHint: subType.isNotEmpty ? subType : 'Claude OAuth',
          configPath: claudePath,
          suggestedProviderName: 'Anthropic',
          suggestedProtocol: 'anthropic',
          suggestedBaseUrl: 'https://api.anthropic.com/v1',
          secretPayload: access,
          expiresAt: expMs,
          suggestedModels: [if (model.isNotEmpty) model],
        ),
      );
    }
  }

  // 3. GitHub Copilot (~/.config/github-copilot/apps.json or hosts.json)
  for (final fileName in const ['apps.json', 'hosts.json']) {
    final copilotPath = _joinPath(home, [
      '.config',
      'github-copilot',
      fileName,
    ]);
    final copilotJson = _readJsonFile(copilotPath);
    if (copilotJson == null) continue;
    String token = '';
    String user = '';
    for (final entry in copilotJson.values) {
      if (entry is Map) {
        final t = _text(entry['oauth_token']);
        if (t.isNotEmpty) {
          token = t;
          user = _text(entry['user']);
          break;
        }
      }
    }
    if (token.isNotEmpty) {
      found.add(
        AiDiscoveredSubscription(
          sourceId: 'copilot',
          kind: 'cli_copilot',
          displayName: 'GitHub Copilot',
          accountName: user.isNotEmpty ? 'Copilot ($user)' : 'GitHub Copilot',
          accountHint: user.isNotEmpty ? 'user: $user' : 'GitHub OAuth',
          configPath: copilotPath,
          suggestedProviderName: 'GitHub Copilot',
          suggestedProtocol: 'openai',
          suggestedBaseUrl: 'https://api.githubcopilot.com',
          secretPayload: token,
        ),
      );
      break;
    }
  }

  // Only import direct API credentials for recognised provider endpoints.
  // Never treat an OpenCode plugin's OAuth session as a provider API key.
  final authPath = _joinPath(home, [
    '.local',
    'share',
    'opencode',
    'auth.json',
  ]);
  final auth = _readJsonFile(authPath);
  if (auth != null) {
    const ids = {
      'openai',
      'anthropic',
      'gemini',
      'openrouter',
      'deepseek',
      'groq',
      'mistral',
      'xai',
      'together',
      'fireworks',
    };
    final openCodeProviders = {
      for (final p in kAiProviderPresets)
        if (ids.contains(p.id)) (p.id == 'gemini' ? 'google' : p.id): p,
    };
    final config = _joinPath(home, ['.config', 'opencode', 'opencode.json']);
    final configPath = File('${config}c').existsSync() ? '${config}c' : config;
    final settings = _readJsonFile(configPath);
    if (File(configPath).existsSync() && settings == null) return found;
    for (final entry in auth.entries) {
      final provider = openCodeProviders[entry.key];
      final row = entry.value;
      if (provider == null || row is! Map || row['type'] != 'api') continue;
      final key = _text(row['key']);
      if (key.isEmpty || key == 'opencode-oauth-dummy-key') continue;
      final custom = settings?['provider'];
      final override = custom is Map ? custom[entry.key] : null;
      final options = override is Map ? override['options'] : null;
      if (options is Map &&
          options['baseURL'] != null &&
          options['baseURL'] != provider.baseUrl) {
        continue;
      }
      final selected = _text(settings?['model']);
      final prefix = '${entry.key}/';
      found.add(
        AiDiscoveredSubscription(
          sourceId: 'opencode-${entry.key}',
          kind: 'api_key',
          displayName: 'OpenCode · ${provider.name}',
          accountName: 'OpenCode · ${provider.name}',
          accountHint: '',
          configPath: authPath,
          suggestedProviderName: provider.name,
          suggestedProtocol: provider.protocol,
          suggestedBaseUrl: provider.baseUrl,
          suggestedModels: [
            if (selected.startsWith(prefix) && selected.length > prefix.length)
              selected.substring(prefix.length),
          ],
          secretPayload: key,
        ),
      );
    }
  }
  return found;
}
