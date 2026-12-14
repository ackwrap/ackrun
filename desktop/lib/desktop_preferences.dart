import 'dart:io';

import 'package:ackwrap_ui/ackwrap_ui.dart';

File? desktopPreferenceFile(String name) {
  final env = Platform.environment;
  final home = env['HOME'];
  final base = switch (Platform.operatingSystem) {
    'windows' => env['APPDATA'] ?? env['LOCALAPPDATA'],
    'macos' => home == null ? null : '$home/Library/Application Support',
    _ => env['XDG_CONFIG_HOME'] ?? (home == null ? null : '$home/.config'),
  };
  if (base == null || base.isEmpty) return null;
  final separator = Platform.pathSeparator;
  return File('$base${separator}Ackwrap Desktop$separator$name');
}

Future<void> writeDesktopPreference(File? file, String value) async {
  if (file == null) throw const FileSystemException();
  await file.parent.create(recursive: true);
  final temporary = await file.parent.createTemp('.preference-');
  final pending = File('${temporary.path}${Platform.pathSeparator}value');
  try {
    await pending.writeAsString(value, flush: true);
    await pending.rename(file.path);
  } finally {
    if (await pending.exists()) await pending.delete();
    await temporary.delete();
  }
}

class DesktopMotionPreference {
  DesktopMotionPreference(this._file);
  DesktopMotionPreference.local()
    : _file = desktopPreferenceFile('simplified-motion');

  final File? _file;
  bool _simplified = false;
  bool get simplified => _simplified;

  Future<void> load() async {
    try {
      _simplified = (await _file?.readAsString())?.trim() == 'true';
    } on FileSystemException {
      _simplified = false;
    } on FormatException {
      _simplified = false;
    }
  }

  Future<void> save(bool value) async {
    await writeDesktopPreference(_file, '$value');
    _simplified = value;
  }
}

class DesktopThemePreference {
  DesktopThemePreference(this._file);
  DesktopThemePreference.local() : _file = desktopPreferenceFile('theme');

  final File? _file;
  AckwrapAppearance? value;
  Future<void> _pending = Future.value();

  Future<void> load() async {
    try {
      final name = (await _file?.readAsString())?.trim();
      value = AckwrapAppearance.values
          .where((item) => item.name == name)
          .firstOrNull;
    } on FileSystemException {
      value = null;
    } on FormatException {
      value = null;
    }
  }

  // Keep a later selection from being overwritten by a slow previous write.
  Future<void> save(AckwrapAppearance next) {
    value = next;
    return _pending = _pending.then((_) async {
      try {
        await writeDesktopPreference(_file, next.name);
      } on FileSystemException {
        // The current session can still use the selected appearance.
      }
    });
  }
}
