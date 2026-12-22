import 'dart:convert';
import 'dart:io';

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

Map<String, dynamic>? _readJsonFile(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    final stat = f.statSync();
    if (stat.size <= 0 || stat.size > 512 * 1024) return null;
    final decoded = jsonDecode(f.readAsStringSync());
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  } catch (_) {
    return null;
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
    final access = (tokens['access_token'] as String? ?? '').trim();
    final apiKey = (codexJson['OPENAI_API_KEY'] as String? ?? '').trim();
    final acctId = (tokens['account_id'] as String? ?? '').trim();
    final idToken = (tokens['id_token'] as String? ?? '').trim();
    final tokenToUse = access.isNotEmpty ? access : apiKey;
    if (tokenToUse.isNotEmpty) {
      final claims = _decodeJwtPayload(idToken.isNotEmpty ? idToken : access);
      final email = _redactEmail(claims?['email'] as String? ?? '');
      final authClaim = claims?['https://api.openai.com/auth'] is Map
          ? Map<String, dynamic>.from(
              claims!['https://api.openai.com/auth'] as Map,
            )
          : const <String, dynamic>{};
      final plan = (authClaim['chatgpt_plan_type'] as String? ?? '').trim();
      final expSec = (claims?['exp'] as num?)?.toInt() ?? 0;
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
          kind: 'cli_codex',
          displayName: 'Codex CLI (ChatGPT)',
          accountName: plan.isNotEmpty ? 'Codex ($plan)' : 'Codex Subscription',
          accountHint: hintParts.isEmpty ? 'OAuth token' : hintParts.join(' · '),
          configPath: codexPath,
          suggestedProviderName: 'OpenAI',
          suggestedProtocol: 'openai',
          suggestedBaseUrl: 'https://api.openai.com/v1',
          secretPayload: secretPayload,
          expiresAt: expSec > 0 ? expSec * 1000 : 0,
          suggestedModels: const ['gpt-5', 'gpt-5-mini'],
        ),
      );
    }
  }

  // 2. Claude Code (~/.claude/.credentials.json)
  final claudePath = _joinPath(home, ['.claude', '.credentials.json']);
  final claudeJson = _readJsonFile(claudePath);
  if (claudeJson != null) {
    final oauth = claudeJson['claudeAiOauth'] is Map
        ? Map<String, dynamic>.from(claudeJson['claudeAiOauth'] as Map)
        : const <String, dynamic>{};
    final access = (oauth['accessToken'] as String? ?? '').trim();
    if (access.isNotEmpty) {
      final subType = (oauth['subscriptionType'] as String? ?? '').trim();
      final expMs = (oauth['expiresAt'] as num?)?.toInt() ?? 0;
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
          suggestedModels: const ['claude-sonnet-4-5', 'claude-opus-4-1'],
        ),
      );
    }
  }

  // 3. Gemini CLI (~/.gemini/oauth_creds.json)
  final geminiPath = _joinPath(home, ['.gemini', 'oauth_creds.json']);
  final geminiJson = _readJsonFile(geminiPath);
  if (geminiJson != null) {
    final access = (geminiJson['access_token'] as String? ?? '').trim();
    if (access.isNotEmpty) {
      final expMs = (geminiJson['expiry_date'] as num?)?.toInt() ?? 0;
      found.add(
        AiDiscoveredSubscription(
          sourceId: 'gemini',
          kind: 'cli_gemini',
          displayName: 'Gemini CLI',
          accountName: 'Gemini CLI OAuth',
          accountHint: 'Google OAuth',
          configPath: geminiPath,
          suggestedProviderName: 'Google Gemini',
          suggestedProtocol: 'gemini',
          suggestedBaseUrl: 'https://generativelanguage.googleapis.com/v1beta',
          secretPayload: access,
          expiresAt: expMs,
          suggestedModels: const ['gemini-2.5-pro', 'gemini-2.5-flash'],
        ),
      );
    }
  }

  // 4. GitHub Copilot (~/.config/github-copilot/apps.json or hosts.json)
  for (final fileName in const ['apps.json', 'hosts.json']) {
    final copilotPath = _joinPath(home, ['.config', 'github-copilot', fileName]);
    final copilotJson = _readJsonFile(copilotPath);
    if (copilotJson == null) continue;
    String token = '';
    String user = '';
    for (final entry in copilotJson.values) {
      if (entry is Map) {
        final t = (entry['oauth_token'] as String? ?? '').trim();
        if (t.isNotEmpty) {
          token = t;
          user = (entry['user'] as String? ?? '').trim();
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
          suggestedModels: const ['gpt-5', 'claude-sonnet-4.5'],
        ),
      );
      break;
    }
  }

  return found;
}
