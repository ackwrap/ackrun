import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'generated/app_localizations.dart';

export 'generated/app_localizations.dart' show AppLocalizations;

const supportedDesktopLocales = AppLocalizations.supportedLocales;
final _locale = ValueNotifier(supportedDesktopLocales.first);
var _strings = lookupAppLocalizations(_locale.value);

Locale get desktopLocale => _locale.value;
ValueListenable<Locale> get desktopLocaleChanges => _locale;
AppLocalizations get strings => _strings;
String desktopLanguageName(Locale locale) =>
    lookupAppLocalizations(locale).languageName;

Locale? desktopLocaleForTag(String? tag) {
  for (final locale in supportedDesktopLocales) {
    if (locale.toLanguageTag() == tag) return locale;
  }
  return null;
}

/// Select the language for this engine, including validation outside widgets.
void initializeDesktopLanguage(
  List<Locale> systemLocales, {
  Locale? preferred,
}) {
  final locale =
      preferred ??
      basicLocaleListResolution(systemLocales, supportedDesktopLocales);
  if (locale == _locale.value) return;
  _strings = lookupAppLocalizations(locale);
  _locale.value = locale;
}

File? _preferenceFile() {
  final env = Platform.environment;
  final home = env['HOME'];
  final base = switch (Platform.operatingSystem) {
    'windows' => env['APPDATA'] ?? env['LOCALAPPDATA'],
    'macos' => home == null ? null : '$home/Library/Application Support',
    _ => env['XDG_CONFIG_HOME'] ?? (home == null ? null : '$home/.config'),
  };
  if (base == null || base.isEmpty) return null;
  final separator = Platform.pathSeparator;
  return File('$base${separator}Ackwrap Desktop${separator}language');
}

class DesktopLanguagePreference {
  DesktopLanguagePreference(this._file);
  DesktopLanguagePreference.local() : _file = _preferenceFile();

  final File? _file;
  Locale? _preferred;
  Locale? get preferred => _preferred;

  Future<void> load() async {
    final file = _file;
    if (file == null) return;
    try {
      _preferred = desktopLocaleForTag((await file.readAsString()).trim());
    } on FileSystemException {
      _preferred = null;
    } on FormatException {
      _preferred = null;
    }
  }

  Future<void> save(Locale? locale) async {
    final file = _file;
    if (file == null) throw const FileSystemException();
    await file.parent.create(recursive: true);
    final temporary = await file.parent.createTemp('.language-');
    final pending = File('${temporary.path}${Platform.pathSeparator}language');
    try {
      await pending.writeAsString(locale?.toLanguageTag() ?? '', flush: true);
      await pending.rename(file.path);
      _preferred = locale;
    } finally {
      if (await pending.exists()) await pending.delete();
      await temporary.delete();
    }
  }
}
