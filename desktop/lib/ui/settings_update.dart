part of 'settings_page.dart';

// Closing this view only stops observation. The backend owns the install
// and prevents a second submission, even across a panel restart.
class AppUpdateDialog extends StatelessWidget {
  const AppUpdateDialog({super.key, required this.api});

  final DesktopSettingsApi api;

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    title: Text(strings.checkAckwrapUpdate),
    size: AckwrapDialogSize.large,
    content: _UpdateStatusCard(api: api, checkOnOpen: true),
    actions: [
      AckwrapActionButton(
        label: strings.close,
        onPressed: () => Navigator.of(context).maybePop(),
      ),
    ],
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
  final _preferences = GlobalKey<_UpdatePreferencesState>();

  @override
  Widget build(BuildContext context) {
    final status = _UpdateStatusCard(
      key: _status,
      api: widget.api,
      preferencesPending: () => _preferences.currentState?.pending ?? false,
    );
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
