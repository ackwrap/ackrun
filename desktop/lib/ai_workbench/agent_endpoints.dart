import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ai_client_integrator.dart';

typedef AgentCommand = Future<String> Function(
  String binary,
  List<String> args,
);

/// A port supplied by the user pins the connection. Otherwise, try the last
/// verified address, then ask the original client again. No port sweeps.
class AgentEndpoints {
  AgentEndpoints(this.integrator, this.command, {this.codexListeners});

  final AiClientIntegrator integrator;
  final AgentCommand command;
  final Future<List<String>> Function()? codexListeners;
  final _verified = <AiCliClient, Uri>{};
  Future<Uri?>? _status;
  DateTime? _noServiceUntil;
  DateTime? _serviceExpires;

  void remember(AiCliClient agent, Uri uri) {
    _verified[agent] = uri;
    if (agent == AiCliClient.openCode) {
      _noServiceUntil = null;
      _serviceExpires = DateTime.now().add(const Duration(minutes: 1));
    }
  }

  Stream<Uri> candidates(
    AiCliClient agent,
    int port, {
    bool background = false,
  }) async* {
    final codex = agent == AiCliClient.codex;
    if (port != 0) {
      yield Uri(scheme: codex ? 'ws' : 'http', host: '127.0.0.1', port: port);
      return;
    }
    if (!codex && _serviceExpires?.isBefore(DateTime.now()) == true) {
      _verified.remove(agent);
    }
    final cached = _verified[agent];
    if (cached != null) {
      yield cached;
      // Iteration continues only after the consumer rejected this endpoint.
      if (_verified[agent] == cached) _verified.remove(agent);
    }
    if (!codex) {
      if (background && _noServiceUntil?.isAfter(DateTime.now()) == true) {
        return;
      }
      final uri = await (_status ??= _openCode().whenComplete(
        () => _status = null,
      ));
      if (uri == null) {
        _noServiceUntil = DateTime.now().add(const Duration(seconds: 10));
      } else {
        // Missing usage for one session doesn't rule out other sessions
        // on this service. Keep its status address for the rest of the batch.
        remember(agent, uri);
        if (uri != cached) yield uri;
      }
      return;
    }
    final seen = <Uri>{?cached};
    final home = integrator.resolveHomeDirectory();
    final custom = integrator.homeDirectoryOverride == null
        ? Platform.environment['CODEX_HOME']
        : null;
    // Same control socket as Codex's own daemon client and the upstream
    // provider adapter (internal/provider/codex_continue.go, 2fbf85d).
    final base = custom != null && Directory(custom).isAbsolute
        ? custom
        : home == null
        ? null
        : '${home.path}/.codex';
    if (base != null) {
      final socket = await _socket(
        '$base/app-server-control/app-server-control.sock',
      );
      if (socket != null && seen.add(socket)) yield socket;
    }
    if (codexListeners == null && integrator.homeDirectoryOverride != null) {
      return;
    }
    final listeners = await (codexListeners ?? _runningCodex)();
    for (final address in listeners) {
      final uri = address.startsWith('unix://')
          ? await _socket(address.substring(7))
          : _loopback(address, 'ws');
      if (uri != null && seen.add(uri)) yield uri;
    }
  }

  static Future<Uri?> _socket(String path) async {
    if (path.isEmpty ||
        !File(path).isAbsolute ||
        (Platform.isWindows && !RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(path))) {
      return null;
    }
    try {
      // Long CODEX_HOME paths can point to a shorter socket via a link.
      final file = File(path);
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return null;
      final actual = type == FileSystemEntityType.link
          ? File(await file.resolveSymbolicLinks())
          : file;
      if (Platform.isWindows && actual.uri.host.isNotEmpty) return null;
      return actual.absolute.uri;
    } on FileSystemException {
      return null;
    }
  }

  static Uri? _loopback(String address, String scheme) {
    final uri = Uri.tryParse(address);
    if (uri == null ||
        uri.scheme != scheme ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path != '' && uri.path != '/') ||
        !{'127.0.0.1', 'localhost', '::1'}.contains(uri.host) ||
        !uri.hasPort ||
        uri.port <= 0 ||
        uri.port > 65535) {
      return null;
    }
    return Uri(
      scheme: scheme,
      host: uri.host == 'localhost' ? '127.0.0.1' : uri.host,
      port: uri.port,
    );
  }

  Future<Uri?> _openCode() async {
    try {
      final binary = await integrator.localExecutable(AiCliClient.openCode);
      if (binary == null || !File(binary).isAbsolute) return null;
      final result = await command(binary, ['service', 'status']);
      final plain = result.replaceAll(RegExp(r'\x1b\[[0-9;]*m'), '');
      for (final token in plain.split(RegExp(r'\s+'))) {
        final uri = _loopback(token, 'http');
        if (uri != null) return uri;
      }
    } on Exception {
      // An old CLI or a stopped service may not report an address.
    }
    return null;
  }

  // Read only --listen values from the current user's Codex app servers.
  // Never use an arbitrary URL found in a prompt or session transcript.
  static final _listen = RegExp(
    r'''(?:^|\s)["']?--listen(?:=|["']?\s+)["']?(ws://[^\s"']+|unix://[^\s"']+)["']?(?=\s|$)''',
  );
  static List<String> parseListeners(String line) {
    if (!RegExp(
      r'''^\s*["']?(?:(?:[a-z]:)?[\\/](?:[^"']*[\\/])?)?codex(?:\.exe)?["']?\s+["']?app-server["']?(?:\s|$)''',
      caseSensitive: false,
    ).hasMatch(line)) {
      return [];
    }
    return _listen.allMatches(line).map((m) => m[1]!).toList();
  }

  Future<List<String>> _runningCodex() async {
    try {
      if (Platform.isWindows) {
        final root = Platform.environment['SystemRoot'];
        if (root == null) return [];
        final result = await command(
          '$root/System32/WindowsPowerShell/v1.0/powershell.exe',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'''
$sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
Get-CimInstance -ClassName Win32_Process -Filter "Name='codex.exe' AND CommandLine LIKE '%app-server%' AND CommandLine LIKE '%--listen%'" | ForEach-Object {
  if ((Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid).Sid -eq $sid -and
      $_.CommandLine -match '^\s*"?([^"]*\\)?codex\.exe"?\s+"?app-server"?(\s|$)') {
    foreach ($m in [regex]::Matches($_.CommandLine, '(?:^|\s)"?--listen(?:=|"?\s+)"?((?:ws|unix)://[^\s"]+)"?(?=\s|$)')) {
      $m.Groups[1].Value
    }
  }
}
''',
          ],
        );
        return const LineSplitter()
            .convert(result)
            .map((s) => s.trim())
            .toList();
      }
      if (!Platform.isMacOS && !Platform.isLinux) return [];
      final uid = (await command('/usr/bin/id', ['-u'])).trim();
      if (!RegExp(r'^\d+$').hasMatch(uid)) return [];
      final ids = (await command('/usr/bin/pgrep', [
        '-u',
        uid,
        '-x',
        'codex',
      ])).split(RegExp(r'\s+')).where((s) => RegExp(r'^\d+$').hasMatch(s));
      if (ids.isEmpty) return [];
      final args = await command('/bin/ps', [
        '-ww',
        '-p',
        ids.join(','),
        '-o',
        'args=',
      ]);
      return const LineSplitter().convert(args).expand(parseListeners).toList();
    } on Exception {
      return [];
    }
  }
}
