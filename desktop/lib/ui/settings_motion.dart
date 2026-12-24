part of 'settings_page.dart';

class _DesktopDisplaySetting extends StatefulWidget {
  const _DesktopDisplaySetting(this.display);
  final DesktopDisplayPreference display;

  @override
  State<_DesktopDisplaySetting> createState() => _DesktopDisplaySettingState();
}

class _DesktopDisplaySettingState extends State<_DesktopDisplaySetting> {
  bool _failed = false;

  Future<void> _change({int? percent, AckwrapDensity? density}) async {
    try {
      await widget.display.save(percent: percent, density: density);
      if (mounted && _failed) setState(() => _failed = false);
    } on FileSystemException {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final display = widget.display;
    Widget group(String title, List<Widget> choices) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        Wrap(spacing: 6, runSpacing: 6, children: choices),
      ],
    );
    return _SettingsCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          _SettingsHeading(
            title: strings.desktopDisplay,
            icon: Icons.desktop_windows_outlined,
          ),
          Wrap(
            spacing: 40,
            runSpacing: 12,
            children: [
              group(strings.desktopScale, [
                for (final scale in DesktopDisplayPreference.scales)
                  AckwrapChoice(
                    key: ValueKey('desktop-scale-$scale'),
                    label: scale == 0 ? strings.systemDefault : '$scale%',
                    selected: display.percent == scale,
                    onPressed: () => _change(percent: scale),
                  ),
              ]),
              group(strings.desktopDensity, [
                for (final density in DesktopDisplayPreference.densities)
                  AckwrapChoice(
                    key: ValueKey('desktop-density-${density.name}'),
                    label: switch (density) {
                      AckwrapDensity.standard => strings.desktopStandard,
                      AckwrapDensity.comfortable => strings.desktopComfortable,
                      _ => strings.desktopCompact,
                    },
                    selected: display.density == density,
                    onPressed: () => _change(density: density),
                  ),
              ]),
            ],
          ),
          Text(
            strings.desktopScaleHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_failed)
            AckwrapNotice(
              message: strings.desktopDisplaySaveFailed,
              isError: true,
            ),
        ],
      ),
    );
  }
}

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
