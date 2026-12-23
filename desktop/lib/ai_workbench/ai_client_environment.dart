import 'dart:convert';
import 'dart:io';

import 'ai_client_integrator.dart';

/// A project never supplies a shell command, credentials, or an executable.
class AiProjectLaunch {
  const AiProjectLaunch({
    required this.environment,
    required this.directory,
    required this.client,
    required this.executable,
    this.model = '',
    this.effort = '',
    this.resumeID = '',
    this.agyModel,
  });

  final String environment, directory, executable, model, effort, resumeID;
  final AiCliClient client;
  final String? agyModel;
  static final _unsafe = RegExp(r'[\x00-\x1f\x7f;"]');
  static final _alias = RegExp(r'^ackwrap-project-[A-Za-z0-9_-]+$');

  // CLI arguments adapted from yetone/magpie internal/sessions/sessions.go,
  // resumeCommand at 757c20deefb6a63d4462174c5f91a192145c65c5. MIT, (c) 2026 yetone.
  // Use the existing terminal argument vector, never an arbitrary shell line.
  static final _uuid = RegExp(
    r'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$',
  );
  static final _openCodeSession = RegExp(r'^ses_[a-zA-Z0-9]{8,64}$');
  List<String> get _resumeArguments {
    if (resumeID.isEmpty) return const [];
    if (model.isEmpty) throw const FormatException('Missing project binding');
    return switch (client) {
      AiCliClient.codex when _uuid.hasMatch(resumeID) => ['resume', resumeID],
      AiCliClient.claudeCode when _uuid.hasMatch(resumeID) => [
        '--resume',
        resumeID,
      ],
      AiCliClient.openCode when _openCodeSession.hasMatch(resumeID) => [
        '--session',
        resumeID,
      ],
      _ => throw const FormatException('Unsupported conversation ID'),
    };
  }

  List<String> get arguments {
    if ((model.isNotEmpty && !_alias.hasMatch(model)) ||
        (effort.isNotEmpty &&
            (!(client == AiCliClient.codex ||
                    client == AiCliClient.claudeCode) ||
                !const {'low', 'medium', 'high', 'xhigh'}.contains(effort)))) {
      throw const FormatException('Invalid project settings');
    }
    if (agyModel != null) {
      final selected = model.isEmpty ? agyModel! : model;
      if (client != AiCliClient.antigravity ||
          resumeID.isNotEmpty ||
          (selected.isNotEmpty &&
              !AiClientIntegrator.validAgyModel(selected))) {
        throw const FormatException('Invalid Antigravity selection');
      }
      return [
        '--settings',
        jsonEncode({
          'modelProvider': 'gemini',
          if (selected.isNotEmpty) ...{
            'model': selected,
            'customModelsConfig': {
              'customModels': {
                selected: {
                  'apiProvider': 'API_PROVIDER_GOOGLE_GEMINI',
                  'modelName': selected,
                },
              },
            },
          },
        }),
        if (selected.isNotEmpty) ...['--model', selected],
      ];
    }
    return [
      ..._resumeArguments,
      if (model.isNotEmpty) ...[
        '--model',
        client == AiCliClient.openCode
            ? '${AiClientIntegrator.managedCodexProvider}/$model'
            : model,
      ],
      if (effort.isNotEmpty && client == AiCliClient.codex) ...[
        '-c',
        'model_reasoning_effort=$effort',
      ],
      if (effort.isNotEmpty && client == AiCliClient.claudeCode) ...[
        '--effort',
        effort,
      ],
    ];
  }

  // OpenCode expects a model registered under its provider. Merge just this
  // model into the process configuration without touching any user file.
  String? get openCodeConfig =>
      client == AiCliClient.openCode && model.isNotEmpty
      ? jsonEncode({
          'provider': {
            AiClientIntegrator.managedCodexProvider: {
              'models': {
                model: {'name': model},
              },
            },
          },
        })
      : null;

  static bool validDirectory(
    String environment,
    String directory, {
    required bool windows,
  }) {
    if (_unsafe.hasMatch(directory)) return false;
    if (environment == 'native' && windows) {
      return RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(directory);
    }
    return directory.startsWith('/') &&
        !directory.startsWith('//') &&
        (environment == 'native' || !directory.contains(r'\'));
  }

  void validate({required bool windows}) {
    final extension = windows && environment == 'native'
        ? r'\.(exe|cmd|bat)$'
        : r'$';
    if (!validDirectory(environment, directory, windows: windows) ||
        !validDirectory(environment, executable, windows: windows) ||
        _unsafe.hasMatch(executable) ||
        !RegExp(
          '^${client.id}$extension',
          caseSensitive: false,
        ).hasMatch(executable.split(RegExp(r'[/\\]')).last)) {
      throw const FormatException('Invalid project path');
    }
    if (environment != 'native' &&
        (!windows ||
            !environment.startsWith('wsl:') ||
            !AiClientPlatform.validDistribution(environment.substring(4)))) {
      throw const FormatException('Invalid environment');
    }
  }

  // Read only the two named variables in the child. Never source the file as
  // shell code or put a key into arguments, history or the parent environment.
  List<String> get posixCommand => [
    if (agyModel != null) ...[
      '/bin/sh',
      '-c',
      r'''unset GEMINI_API_KEY GOOGLE_GEMINI_BASE_URL
while IFS= read -r line; do
  case "$line" in
    GEMINI_API_KEY=*|GOOGLE_GEMINI_BASE_URL=*) export "$line" ;;
  esac
done < "$HOME/.gemini/antigravity-cli/ackwrap-launch.env"
[ -n "$GEMINI_API_KEY" ] && [ -n "$GOOGLE_GEMINI_BASE_URL" ] || exit 1
exec "$@"''',
      'agy',
    ],
    executable,
    ...arguments,
  ];

  List<String> windowsArguments() {
    validate(windows: true);
    final config = openCodeConfig;
    if (environment != 'native') {
      return [
        'new-tab',
        '--',
        'wsl.exe',
        '--distribution',
        environment.substring(4),
        '--cd',
        directory,
        '--exec',
        if (config != null) ...[
          '/usr/bin/env',
          'OPENCODE_CONFIG_CONTENT=$config',
        ],
        ...posixCommand,
      ];
    }
    // Only the detected executable and validated CLI arguments enter
    // PowerShell. The project directory stays a separate Terminal option.
    String quote(String s) => "'${s.replaceAll("'", "''")}'";
    final invocation = [executable, ...arguments].map(quote).join(' ');
    if (agyModel != null) {
      // Windows PowerShell passes the JSON to a native process through its
      // legacy argument binder. Protect inner quotes independently of the path.
      final args = arguments
          .map((s) => quote(s.replaceAll('"', r'\"')))
          .join(' ');
      final script =
          r'''$f = Join-Path $HOME '.gemini\antigravity-cli\ackwrap-launch.env'
$vars = @{}
foreach ($line in [IO.File]::ReadAllLines($f)) {
  if ($line -cmatch '^(GEMINI_API_KEY|GOOGLE_GEMINI_BASE_URL)=(.+)$') { $vars[$Matches[1]] = $Matches[2] }
}
if (!$vars.GEMINI_API_KEY -or !$vars.GOOGLE_GEMINI_BASE_URL) { throw 'Missing Antigravity launch settings' }
$env:GEMINI_API_KEY = $vars.GEMINI_API_KEY
$env:GOOGLE_GEMINI_BASE_URL = $vars.GOOGLE_GEMINI_BASE_URL
'''
          '& ${quote(executable)} $args';
      return [
        'new-tab',
        '--startingDirectory',
        directory,
        '--',
        'powershell.exe',
        '-NoLogo',
        '-NoProfile',
        '-Command',
        script,
      ];
    }
    return [
      'new-tab',
      '--startingDirectory',
      directory,
      '--',
      'powershell.exe',
      '-NoLogo',
      '-NoProfile',
      '-NoExit',
      '-Command',
      [
        if (config != null) '\$env:OPENCODE_CONFIG_CONTENT=${quote(config)}',
        '& $invocation',
      ].join('\n'),
    ];
  }
}

class AiClientPlatform {
  const AiClientPlatform();
  bool get supportsWsl => Platform.isWindows;

  static bool validDistribution(String name) =>
      RegExp(r'^[A-Za-z0-9][A-Za-z0-9._ -]{0,127}$').hasMatch(name);

  static List<String> parseDistributions(List<int> bytes) {
    // wsl.exe normally writes UTF-16LE to a pipe. Some installations use UTF-8.
    final wide =
        bytes.contains(0) ||
        (bytes.length >= 2 && bytes[0] == 255 && bytes[1] == 254);
    final output = wide
        ? String.fromCharCodes([
            for (var i = 0; i + 1 < bytes.length; i += 2)
              bytes[i] | (bytes[i + 1] << 8),
          ])
        : utf8.decode(bytes);
    return const LineSplitter()
        .convert(output.replaceFirst('\ufeff', ''))
        .map((s) => s.trim())
        .where(validDistribution)
        .toSet()
        .toList()
      ..sort();
  }

  Future<List<String>> distributions() async {
    if (!supportsWsl) return const [];
    final result = await Process.run(
      'wsl.exe',
      ['--list', '--quiet'],
      stdoutEncoding: null,
      stderrEncoding: null,
    ).timeout(const Duration(seconds: 8));
    if (result.exitCode != 0) throw const ProcessException('wsl.exe', []);
    return parseDistributions(result.stdout as List<int>);
  }

  static Future<String> _wsl(String name, List<String> command) async {
    final result = await Process.run(
      'wsl.exe',
      ['--distribution', name, '--exec', ...command],
      stdoutEncoding: utf8,
      stderrEncoding: null,
    ).timeout(const Duration(seconds: 12));
    if (result.exitCode != 0) throw const ProcessException('wsl.exe', []);
    return (result.stdout as String).trim();
  }

  Future<AiClientIntegrator> wslIntegrator(String name) async {
    if (!supportsWsl || !validDistribution(name)) throw const FormatException();
    final linuxHome = await _wsl(name, [
      '/bin/sh',
      '-c',
      r'printf "%s" "$HOME"',
    ]);
    if (!linuxHome.startsWith('/') ||
        linuxHome
            .split('/')
            .skip(1)
            .any(
              (segment) =>
                  segment.isEmpty ||
                  segment == '.' ||
                  segment == '..' ||
                  RegExp(r'[\\:\x00-\x1f]').hasMatch(segment),
            )) {
      throw const FormatException('Invalid home');
    }
    final home = Directory(
      '\\\\wsl.localhost\\$name${linuxHome.replaceAll('/', r'\')}',
    );
    if (!await home.exists()) throw const FileSystemException();
    return AiClientIntegrator(
      homeDirectoryOverride: home,
      projectDirectory: (path) {
        if (!AiProjectLaunch.validDirectory('wsl:$name', path, windows: true) ||
            path.split('/').any((s) => s == '.' || s == '..')) {
          throw const FormatException('Invalid project');
        }
        return Directory(
          '\\\\wsl.localhost\\$name${path.replaceAll('/', r'\')}',
        );
      },
      inspectBinary: (client) async {
        try {
          final path = await _wsl(name, [
            '/bin/sh',
            '-lc',
            'command -v ${client.id}',
          ]);
          if (!path.startsWith('/') || path.contains('\n')) {
            throw const FormatException();
          }
          var version = '';
          try {
            version = AiClientIntegrator.versionLine(
              await _wsl(name, [path, '--version']),
            );
          } on Exception {
            // Available without usable version information.
          }
          return (installed: true, version: version, path: path);
        } on Exception {
          return (installed: false, version: '', path: '');
        }
      },
      restrictPermissions: (file) {
        final root = '\\\\wsl.localhost\\$name\\';
        if (!file.path.startsWith(root)) {
          throw const FileSystemException();
        }
        final path =
            '/${file.path.substring(root.length).replaceAll(r'\', '/')}';
        if (path.split('/').any((s) => s == '.' || s == '..')) {
          throw const FileSystemException();
        }
        final result = Process.runSync(
          'wsl.exe',
          ['--distribution', name, '--exec', 'chmod', '600', '--', path],
          stdoutEncoding: null,
          stderrEncoding: null,
        );
        if (result.exitCode != 0) {
          throw const FileSystemException('Cannot secure file');
        }
      },
    );
  }

  Future<void> openConfigDirectory(String configPath) async {
    if (configPath.isEmpty) throw const FileSystemException();
    final directory = File(configPath).parent;
    if (!await directory.exists()) throw const FileSystemException();
    await Process.start(
      Platform.isWindows
          ? 'explorer.exe'
          : Platform.isMacOS
          ? 'open'
          : 'xdg-open',
      [directory.path],
      mode: ProcessStartMode.detached,
    );
  }

  Future<void> launch(AiProjectLaunch request) async {
    request.validate(windows: Platform.isWindows);
    if (request.environment == 'native') {
      if (!await Directory(request.directory).exists() ||
          !await File(request.executable).exists()) {
        throw const FileSystemException();
      }
    } else {
      await _wsl(request.environment.substring(4), [
        '/usr/bin/test',
        '-d',
        request.directory,
      ]);
    }
    if (Platform.isWindows) {
      final result = await Process.run(
        'wt.exe',
        request.windowsArguments(),
        stdoutEncoding: null,
        stderrEncoding: null,
      ).timeout(const Duration(seconds: 12));
      if (result.exitCode != 0) throw const ProcessException('wt.exe', []);
      return;
    }
    final command = [
      if (request.openCodeConfig != null) ...[
        '/usr/bin/env',
        'OPENCODE_CONFIG_CONTENT=${request.openCodeConfig}',
      ],
      ...request.posixCommand,
    ];
    if (Platform.isMacOS) {
      const script =
          'on run args\n'
          'set line to "cd " & quoted form of item 1 of args & " && exec"\n'
          'repeat with arg in rest of args\n'
          'set line to line & " " & quoted form of (arg as text)\n'
          'end repeat\n'
          'tell application "Terminal" to do script line\n'
          'end run';
      final result = await Process.run('/usr/bin/osascript', [
        '-e',
        script,
        request.directory,
        ...command,
      ]);
      if (result.exitCode != 0) throw const ProcessException('osascript', []);
      return;
    }
    await Process.start(
      'x-terminal-emulator',
      ['-e', ...command],
      workingDirectory: request.directory,
      mode: ProcessStartMode.detached,
    );
  }
}
