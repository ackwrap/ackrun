import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' as cockpit;

import '../desktop_preferences.dart';
import 'generated/app_localizations.dart';

export 'generated/app_localizations.dart' show AppLocalizations;

const supportedDesktopLocales = AppLocalizations.supportedLocales;
// AckTier opens its dialogs on the host navigator, above the workbench theme.
const desktopLocalizationDelegates = [
  ...AppLocalizations.localizationsDelegates,
  ...cockpit.GlobalMaterialLocalizations.delegates,
];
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

class DesktopLanguagePreference {
  DesktopLanguagePreference(this._file);
  DesktopLanguagePreference.local() : _file = desktopPreferenceFile('language');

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
    await writeDesktopPreference(_file, locale?.toLanguageTag() ?? '');
    _preferred = locale;
  }
}
