part of 'ai_workbench_page.dart';

extension _AiReminderPanel on _AiWorkbenchPageState {
  Widget _reminderSettings() {
    final prefs = _Row.from(workspaceSettings['alerts'] as Map? ?? const {});
    Future<void> change(String key, Object value) async {
      if (_busy) return;
      final call = widget.call;
      if (key == 'system' && value == true) {
        bool allowed = false;
        try {
          allowed =
              await ackwrapWindowChannel.invokeMethod<bool>(
                'aiNotificationPermission',
              ) ??
              false;
        } on PlatformException {
          allowed = false;
        }
        if (!mounted || call != widget.call || _busy) return;
        if (!allowed) {
          _updateState(() => _error = strings.aiAlertFallback);
          AckwrapToastHost.show(context, strings.aiAlertFallback);
          return;
        }
      }
      await _send(
        ManagementRoute.postAiWorkspace,
        body: {
          'action': 'alert_settings',
          'settings': {
            'alerts': {...prefs, key: value},
          },
        },
      );
    }

    Widget toggle(String key, String name) => SwitchListTile.adaptive(
      key: ValueKey('ai-alert-$key'),
      contentPadding: EdgeInsets.zero,
      value: prefs[key] == true,
      title: Text(name),
      onChanged: _busy ? null : (v) => change(key, v),
    );
    return AdvancedToolSection(
      title: strings.aiAlerts,
      description: strings.aiAlertHint,
      actions: const [],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          toggle('budget', strings.aiAlertBudget),
          toggle('quota', strings.aiAlertQuota),
          Text(strings.aiAlertThreshold),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final n in [0, 3, 5, 10])
                AckwrapChoice(
                  label: n == 0 ? strings.aiAlertOff : '$n',
                  selected: (prefs['failures'] ?? 0) == n,
                  onPressed: () => change('failures', n),
                ),
            ],
          ),
          toggle('system', strings.aiAlertSystem),
        ],
      ),
    );
  }
}

class _AiRecentNotice extends StatefulWidget {
  const _AiRecentNotice({required this.items, required this.onOpen});
  final List<_Row> items;
  final ValueChanged<bool> onOpen;
  @override
  State<_AiRecentNotice> createState() => _AiRecentNoticeState();
}

class _AiRecentNoticeState extends State<_AiRecentNotice> {
  String? hidden;
  @override
  Widget build(BuildContext context) {
    final latest = widget.items.first;
    if (hidden == latest['id']) return const SizedBox.shrink();
    final time = DateTime.fromMillisecondsSinceEpoch(latest['at'] as int);
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: const Icon(Icons.notifications_outlined),
        title: Text(aiNoticeLabel(latest['kind'])),
        subtitle: Text(
          '${MaterialLocalizations.of(context).formatShortDate(time)} · ${TimeOfDay.fromDateTime(time).format(context)}',
        ),
        onTap: () => widget.onOpen(latest['kind'] == 'failures'),
        trailing: IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          icon: const Icon(Icons.close),
          onPressed: () => setState(() => hidden = latest['id']),
        ),
      ),
    );
  }
}
