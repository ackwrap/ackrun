import 'dart:io';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/foundation.dart';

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

class DesktopDisplayPreference extends ChangeNotifier {
  DesktopDisplayPreference(this._file);
  DesktopDisplayPreference.local() : _file = desktopPreferenceFile('display');

  static const scales = [0, 90, 100, 110, 125, 150];
  static const densities = [
    AckwrapDensity.compact,
    AckwrapDensity.standard,
    AckwrapDensity.comfortable,
  ];
  final File? _file;
  int _percent = 0;
  int get percent => _percent;
  double get scale => percent == 0 ? 1 : percent / 100;
  AckwrapDensity _density = AckwrapDensity.compact;
  AckwrapDensity get density => _density;
  Future<void> _pending = Future.value();

  Future<void> load() async {
    try {
      final text = await _file?.readAsString();
      if (text == null) return;
      final parts = text.trim().split(' ');
      final percent = int.tryParse(parts.first);
      final density = densities.where((d) => d.name == parts.last).firstOrNull;
      if (parts.length != 2 || !scales.contains(percent) || density == null) {
        return;
      }
      _percent = percent!;
      _density = density;
      notifyListeners();
    } on FileSystemException {
      // First launch or a read-only profile.
    } on FormatException {
      // Retain the last valid preferences.
    }
  }

  Future<void> save({int? percent, AckwrapDensity? density}) {
    final change = _pending.then((_) async {
      final zoom = percent ?? _percent;
      final spacing = density ?? _density;
      if (!scales.contains(zoom) || !densities.contains(spacing)) {
        throw ArgumentError('Invalid display preference');
      }
      if (_file != null) {
        await writeDesktopPreference(_file, '$zoom ${spacing.name}');
      }
      _percent = zoom;
      _density = spacing;
      notifyListeners();
    });
    _pending = change.catchError((Object _) {});
    return change;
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
