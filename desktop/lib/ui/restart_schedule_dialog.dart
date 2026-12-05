import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../desktop_settings_api.dart';
import '../l10n/desktop_language.dart';

Future<void> showRestartSchedule(
  BuildContext context,
  DesktopSettingsApi api,
) async {
  final schedule = await showDialog<CoreRestartSchedule>(
    context: context,
    builder: (_) => _RestartScheduleDialog(api: api),
  );
  if (context.mounted && schedule != null) {
    final summary = switch (schedule.mode) {
      RestartMode.off => strings.closedTimeReboot,
      RestartMode.daily => strings.perDay(schedule.time.toString()),
      RestartMode.weekly => '${_weekdays[schedule.weekday]} ${schedule.time}',
    };
    AckwrapToastHost.show(
      context,
      strings.timedRestartSaved(summary.toString()),
      kind: AckwrapToastKind.success,
    );
  }
}

List<String> get _weekdays => [
  strings.sunday,
  strings.monday,
  strings.tuesday,
  strings.wednesday,
  strings.thursday,
  strings.friday,
  strings.saturday,
];

class _RestartScheduleDialog extends StatefulWidget {
  const _RestartScheduleDialog({required this.api});

  final DesktopSettingsApi api;

  @override
  State<_RestartScheduleDialog> createState() => _RestartScheduleDialogState();
}

class _RestartScheduleDialogState extends State<_RestartScheduleDialog> {
  final _form = GlobalKey<FormState>();
  final _time = TextEditingController();
  RestartMode? _mode;
  var _weekday = 1;
  var _storedTime = '';
  var _reading = false;
  var _writing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_reading) return;
    setState(() {
      _reading = true;
      _error = null;
    });
    try {
      final state = await widget.api.getRestartSchedule();
      if (!mounted) return;
      setState(() {
        _mode = state.mode;
        _weekday = state.weekday;
        _time.text = _storedTime = state.time;
      });
    } catch (_) {
      if (mounted) setState(() => _error = strings.readRestartScheduleFailed);
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _save() async {
    final mode = _mode;
    if (_writing || mode == null || !_form.currentState!.validate()) return;
    setState(() {
      _writing = true;
      _error = null;
    });
    try {
      final schedule = await widget.api.setRestartSchedule((
        mode: mode,
        time: mode == RestartMode.off ? _storedTime : _time.text.trim(),
        weekday: _weekday,
      ));
      if (!mounted) return;
      Navigator.of(context).pop(schedule);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _writing = false;
        _error = strings.unableToConfirmThatTimeRestart;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = _mode;
    return PopScope(
      canPop: !_writing,
      child: AckwrapDialog(
        closable: !_writing,
        title: Text(strings.coreTimedRestart),
        content: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(strings.executeOnBackendTimeZoneAnd),
              const SizedBox(height: 12),
              if (_reading)
                LinearProgressIndicator(
                  semanticsLabel: strings.readTimedRestartSettings,
                ),
              if (mode != null)
                AckwrapFormColumns(
                  columns: 3,
                  children: [
                    AckwrapSelect<RestartMode>(
                      value: mode,
                      label: strings.cycle,
                      items: [
                        DropdownMenuItem(
                          value: RestartMode.off,
                          child: Text(strings.closesTimerRestart),
                        ),
                        DropdownMenuItem(
                          value: RestartMode.daily,
                          child: Text(strings.everyDay),
                        ),
                        DropdownMenuItem(
                          value: RestartMode.weekly,
                          child: Text(strings.weekly),
                        ),
                      ],
                      onChanged: _writing
                          ? null
                          : (mode) => setState(() => _mode = mode),
                    ),
                    AckwrapField(
                      label: strings.time,
                      child: TextFormField(
                        controller: _time,
                        enabled: !_writing && mode != RestartMode.off,
                        inputFormatters: [LengthLimitingTextInputFormatter(5)],
                        decoration: const InputDecoration(
                          hintText: 'HH:mm',
                          errorMaxLines: 2,
                        ),
                        validator: (text) =>
                            mode == RestartMode.off ||
                                DesktopSettingsApi.isScheduleTime(
                                  text?.trim() ?? '',
                                )
                            ? null
                            : strings.enterValid24HourTimeE,
                      ),
                    ),
                    AckwrapSelect<int>(
                      value: _weekday,
                      label: strings.weekly,
                      items: [
                        for (final day in const [1, 2, 3, 4, 5, 6, 0])
                          DropdownMenuItem(
                            value: day,
                            child: Text(_weekdays[day]),
                          ),
                      ],
                      onChanged: _writing || mode != RestartMode.weekly
                          ? null
                          : (day) => setState(() => _weekday = day ?? _weekday),
                    ),
                  ],
                ),
              if (_error case final error?) ...[
                const SizedBox(height: 10),
                AckwrapNotice(message: error, isError: true),
              ],
            ],
          ),
        ),
        actions: [
          OutlinedButton(
            onPressed: _writing ? null : () => Navigator.of(context).pop(),
            child: Text(strings.cancel),
          ),
          if (mode == null && !_reading)
            OutlinedButton(onPressed: _load, child: Text(strings.tryAgain))
          else
            FilledButton(
              onPressed: _writing || mode == null ? null : _save,
              child: Text(_writing ? strings.saving : strings.saveSchedule),
            ),
        ],
      ),
    );
  }
}
