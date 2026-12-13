part of 'settings_page.dart';

class AppUpdateDialog extends StatefulWidget {
  const AppUpdateDialog({super.key, required this.api});

  final DesktopSettingsApi api;

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  bool _installing = false;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_installing,
    child: AckwrapDialog(
      title: Text(strings.checkAckwrapUpdate),
      size: AckwrapDialogSize.large,
      closable: !_installing,
      content: _UpdateStatusCard(
        api: widget.api,
        checkOnOpen: true,
        onInstalling: (value) {
          if (mounted && value != _installing) {
            setState(() => _installing = value);
          }
        },
      ),
      actions: [
        AckwrapActionButton(
          label: strings.close,
          onPressed: _installing
              ? null
              : () => Navigator.of(context).maybePop(),
        ),
      ],
    ),
  );
}

class _AppUpdatePane extends StatefulWidget {
  const _AppUpdatePane({super.key, required this.api});

  final DesktopSettingsApi? api;

  @override
  State<_AppUpdatePane> createState() => _AppUpdatePaneState();
}

class _AppUpdatePaneState extends State<_AppUpdatePane> {
  final _status = GlobalKey();
  final _preferences = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final status = _UpdateStatusCard(key: _status, api: widget.api);
    if (SystemVpnScope.maybeOf(context) != null) {
      return status;
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final preferences = _UpdatePreferences(
          key: _preferences,
          api: widget.api,
        );
        final pair =
            MediaQuery.sizeOf(context).width >= 1024 &&
            constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(696);
        return pair
            ? _SettingsPair(first: status, second: preferences)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [status, preferences],
              );
      },
    );
  }
}
