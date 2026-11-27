part of 'settings_page.dart';

class _DesktopLanguageSetting extends StatefulWidget {
  const _DesktopLanguageSetting({required this.preference});

  final DesktopLanguagePreference preference;

  @override
  State<_DesktopLanguageSetting> createState() =>
      _DesktopLanguageSettingState();
}

class _DesktopLanguageSettingState extends State<_DesktopLanguageSetting> {
  bool _saving = false;
  bool _failed = false;
  int _selectionRevision = 0;

  Future<void> _save(String? tag) async {
    if (_saving || tag == null) return;
    final locale = desktopLocaleForTag(tag);
    if (locale == widget.preference.preferred) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.preference.save(locale);
      initializeDesktopLanguage(
        WidgetsBinding.instance.platformDispatcher.locales,
        preferred: locale,
      );
    } on FileSystemException {
      _failed = true;
      _selectionRevision++;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => _SettingsCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        _SettingsHeading(
          title: strings.languageSetting,
          icon: Icons.language_rounded,
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: AckwrapSelect<String>(
            key: ValueKey(_selectionRevision),
            fieldKey: const ValueKey('desktop-language'),
            label: strings.languageSetting,
            showLabel: false,
            value: widget.preference.preferred?.toLanguageTag() ?? '',
            items: [
              DropdownMenuItem(value: '', child: Text(strings.languageSystem)),
              for (final locale in supportedDesktopLocales)
                DropdownMenuItem(
                  value: locale.toLanguageTag(),
                  child: Text(desktopLanguageName(locale)),
                ),
            ],
            onChanged: _saving ? null : _save,
          ),
        ),
        if (_failed)
          AckwrapNotice(message: strings.languageSaveFailed, isError: true),
      ],
    ),
  );
}
