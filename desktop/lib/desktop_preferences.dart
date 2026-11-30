import 'dart:io';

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
