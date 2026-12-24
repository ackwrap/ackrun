import 'dart:io';

// Windows discovery adapted from internal/proc/{find,path_windows}.go at
// yetone/magpie 3b79fa0. (c) 2026 yetone, MIT.
// See backend/internal/ai/gateway/AI-Gateway-LICENSE.txt.
class WindowsCliSearch {
  final _directories = <String>[];
  final _npmRoots = <String>{};

  WindowsCliSearch(Map<String, String> env, String loginPath) {
    final home = env['USERPROFILE'];
    final local = env['LOCALAPPDATA'];
    final scoop = env['SCOOP'] ?? (home == null ? null : '$home/scoop');
    final seen = <String>{};
    final drive = RegExp(r'^[A-Za-z]:\\');
    final invalid = RegExp(r'[\x00-\x1f";<>|?*]');
    final trailing = RegExp(r'\\+$');
    // Never look relative to the panel's working directory or search UNC shares.
    void add(String entry, {bool npm = false}) {
      var path = entry.trim();
      if (path.length >= 2 && path.startsWith('"') && path.endsWith('"')) {
        path = path.substring(1, path.length - 1);
      }
      path = path.replaceAll('/', r'\');
      if (!drive.hasMatch(path) || invalid.hasMatch(path)) return;
      path = path.replaceFirst(trailing, '');
      if (seen.add(path.toLowerCase())) _directories.add(path);
      if (npm) _npmRoots.add(path);
    }

    for (final path in [env['PATH'] ?? env['Path'] ?? '', loginPath]) {
      for (final dir in path.split(';')) {
        add(dir);
      }
    }
    // An Explorer session may have inherited only Scoop's shims directory.
    final roots = <String>{
      ?scoop,
      for (final path in _directories)
        if (path.toLowerCase().endsWith(r'\scoop\shims'))
          path.substring(0, path.lastIndexOf(r'\')),
    };
    if (home != null) {
      add('$home/.local/bin');
      add('$home/.opencode/bin');
      add('$home/.bun/bin');
    }
    if (env['APPDATA'] case final root?) add('$root/npm', npm: true);
    if (local != null) {
      add('$local/Microsoft/WinGet/Links');
      add('$local/agy/bin');
      add('$local/Volta/bin');
      add('$local/pnpm');
      add('$local/pnpm/bin');
    }
    if (env['NPM_CONFIG_PREFIX'] case final prefix?) add(prefix, npm: true);
    for (final dir in [
      if (env['PNPM_HOME'] case final root?) ...[root, '$root/bin'],
      if (env['BUN_INSTALL'] case final root?) '$root/bin',
      if (env['VOLTA_HOME'] case final root?) '$root/bin',
      for (final root in roots) ...[
        '$root/shims',
        for (final node in ['nodejs', 'nodejs-lts'])
          '$root/apps/$node/current/bin',
      ],
    ]) {
      add(dir);
    }
    // Scoop links current\bin to persist. The latter survives a Node upgrade
    // even when one of the two junctions is missing.
    final nodeBin = RegExp(
      r'^(.+)\\apps\\(nodejs(?:-lts)?)\\current(?:\\bin)?$',
      caseSensitive: false,
    );
    for (final path in _directories.toList()) {
      final match = nodeBin.firstMatch(path);
      if (match == null) continue;
      final root = match[1]!;
      final node = match[2]!;
      add('$root/apps/$node/current/bin', npm: true);
      add('$root/persist/$node/bin', npm: true);
    }
  }

  // npm can install extensionless POSIX and PowerShell shims alongside a
  // .cmd. Only return a program the Windows project launcher accepts.
  Future<String?> find(String name) async {
    for (final directory in _directories) {
      for (final extension in ['exe', 'cmd', 'bat']) {
        final candidate = File('$directory\\$name.$extension');
        if (await _exists(candidate)) return candidate.path;
      }
    }
    return npmExecutable(name);
  }

  // Only look in global package roots. For a broken shim, stay within its
  // own installation instead of silently switching to a different version.
  Future<String?> npmExecutable(String name, {String? shim}) async {
    final binaries = switch (name) {
      'codex' => const [
        r'@openai\codex\node_modules\@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe',
        r'@openai\codex-win32-x64\vendor\x86_64-pc-windows-msvc\bin\codex.exe',
      ],
      'opencode' => const [r'@opencode\cli\bin\opencode.exe'],
      _ => const <String>[],
    };
    if (binaries.isEmpty) return null;
    final parent = shim == null ? null : File(shim).parent.path.toLowerCase();
    for (final directory in _npmRoots) {
      if (parent != null && directory.toLowerCase() != parent) continue;
      for (final binary in binaries) {
        final file = File('$directory\\node_modules\\$binary');
        if (await _exists(file)) return file.path;
      }
    }
    return null;
  }

  static Future<bool> _exists(File file) async {
    try {
      return await file.exists();
    } on FileSystemException {
      // A stale or inaccessible entry must not mask the rest of PATH.
      return false;
    }
  }
}
