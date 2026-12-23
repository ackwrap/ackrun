import 'dart:io';

// Windows discovery adapted from internal/proc/{find,path_windows}.go at
// yetone/magpie 3b79fa0. (c) 2026 yetone, MIT.
// See backend/internal/ai/gateway/AI-Gateway-LICENSE.txt.
class WindowsCliSearch {
  WindowsCliSearch(Map<String, String> environment, String loginPath)
    : _directories = _searchDirectories(environment, loginPath);

  final List<String> _directories;

  static List<String> _searchDirectories(
    Map<String, String> env,
    String loginPath,
  ) {
    final home = env['USERPROFILE'];
    final local = env['LOCALAPPDATA'];
    final scoop = env['SCOOP'] ?? (home == null ? null : '$home/scoop');
    final dirs = <String>[];
    final seen = <String>{};
    final drive = RegExp(r'^[A-Za-z]:\\');
    final invalid = RegExp(r'[\x00-\x1f";<>|?*]');
    final trailing = RegExp(r'\\+$');
    // Never look relative to the panel's working directory or search UNC shares.
    void add(String entry) {
      var path = entry.trim();
      if (path.length >= 2 && path.startsWith('"') && path.endsWith('"')) {
        path = path.substring(1, path.length - 1);
      }
      path = path.replaceAll('/', r'\');
      if (!drive.hasMatch(path) || invalid.hasMatch(path)) return;
      path = path.replaceFirst(trailing, '');
      if (seen.add(path.toLowerCase())) dirs.add(path);
    }

    for (final path in [env['PATH'] ?? env['Path'] ?? '', loginPath]) {
      for (final dir in path.split(';')) {
        add(dir);
      }
    }
    for (final dir in [
      if (home != null) ...[
        '$home/.local/bin',
        '$home/.opencode/bin',
        '$home/.bun/bin',
      ],
      if (env['APPDATA'] case final root?) '$root/npm',
      if (local != null) ...[
        '$local/Microsoft/WinGet/Links',
        '$local/agy/bin',
        '$local/Volta/bin',
        '$local/pnpm',
        '$local/pnpm/bin',
      ],
      ?env['NPM_CONFIG_PREFIX'],
      if (env['PNPM_HOME'] case final root?) ...[root, '$root/bin'],
      if (env['BUN_INSTALL'] case final root?) '$root/bin',
      if (env['VOLTA_HOME'] case final root?) '$root/bin',
      if (scoop != null) ...[
        '$scoop/shims',
        for (final node in ['nodejs', 'nodejs-lts'])
          '$scoop/apps/$node/current/bin',
      ],
    ]) {
      add(dir);
    }
    return dirs;
  }

  // npm can install extensionless POSIX and PowerShell shims alongside a
  // .cmd. Only return a program the Windows project launcher accepts.
  Future<String?> find(String name) async {
    for (final directory in _directories) {
      for (final extension in ['exe', 'cmd', 'bat']) {
        final candidate = File('$directory\\$name.$extension');
        if (await candidate.exists()) return candidate.path;
      }
    }
    return null;
  }
}
