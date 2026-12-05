part of 'settings_page.dart';

class _DesktopMotionSetting extends StatefulWidget {
  const _DesktopMotionSetting({required this.value, required this.onChanged});

  final bool value;
  final Future<void> Function(bool) onChanged;

  @override
  State<_DesktopMotionSetting> createState() => _DesktopMotionSettingState();
}

class _DesktopMotionSettingState extends State<_DesktopMotionSetting> {
  bool _saving = false;
  bool _failed = false;

  Future<void> _save(bool value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.onChanged(value);
    } on FileSystemException {
      _failed = true;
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
        Material(
          type: MaterialType.transparency,
          child: SwitchListTile(
            key: const ValueKey('desktop-simplified-motion'),
            value: widget.value,
            onChanged: _saving ? null : _save,
            title: Text(strings.simplifiedMotion),
            subtitle: Text(strings.simplifiedMotionHelp),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        if (_failed)
          AckwrapNotice(
            message: strings.simplifiedMotionSaveFailed,
            isError: true,
          ),
      ],
    ),
  );
}
