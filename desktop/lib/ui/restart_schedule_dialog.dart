import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../desktop_settings_api.dart';
import 'shared.dart';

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
      RestartMode.off => '已关闭定时重启',
      RestartMode.daily => '每天 ${schedule.time}',
      RestartMode.weekly => '${_weekdays[schedule.weekday]} ${schedule.time}',
    };
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('定时重启已保存：$summary。')));
  }
}

const _weekdays = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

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
      if (mounted) setState(() => _error = '无法读取定时重启设置，请重试。');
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
        _error = '未能确认定时重启已保存，请重试或重新打开检查。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = _mode;
    return PopScope(
      canPop: !_writing,
      child: AlertDialog(
        title: const Text('核心定时重启'),
        scrollable: true,
        content: SizedBox(
          width: 355,
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('按后端的时区执行，仅在核心运行时重启；不会启动已停止的核心。'),
                const SizedBox(height: 12),
                if (_reading)
                  const LinearProgressIndicator(semanticsLabel: '读取定时重启设定'),
                if (mode != null) ...[
                  DropdownButtonFormField<RestartMode>(
                    initialValue: mode,
                    decoration: const InputDecoration(labelText: '频率'),
                    items: const [
                      DropdownMenuItem(
                        value: RestartMode.off,
                        child: Text('关闭'),
                      ),
                      DropdownMenuItem(
                        value: RestartMode.daily,
                        child: Text('每天'),
                      ),
                      DropdownMenuItem(
                        value: RestartMode.weekly,
                        child: Text('每周'),
                      ),
                    ],
                    onChanged: _writing
                        ? null
                        : (mode) => setState(() => _mode = mode),
                  ),
                  if (mode == RestartMode.weekly) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int>(
                      initialValue: _weekday,
                      decoration: const InputDecoration(labelText: '星期'),
                      items: [
                        for (final day in const [1, 2, 3, 4, 5, 6, 0])
                          DropdownMenuItem(
                            value: day,
                            child: Text(_weekdays[day]),
                          ),
                      ],
                      onChanged: _writing
                          ? null
                          : (day) => setState(() => _weekday = day ?? _weekday),
                    ),
                  ],
                  if (mode != RestartMode.off) ...[
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: _time,
                      enabled: !_writing,
                      inputFormatters: [LengthLimitingTextInputFormatter(5)],
                      decoration: const InputDecoration(
                        labelText: '时间 (HH:mm)',
                      ),
                      validator: (text) =>
                          DesktopSettingsApi.isScheduleTime(text?.trim() ?? '')
                          ? null
                          : '请输入有效的 24 小时时间，如 04:00。',
                    ),
                  ],
                ],
                if (_error case final error?) ...[
                  const SizedBox(height: 10),
                  InlineNotice(message: error, isError: true),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _writing ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          if (mode == null && !_reading)
            OutlinedButton(onPressed: _load, child: const Text('重试'))
          else
            FilledButton(
              onPressed: _writing || mode == null ? null : _save,
              child: Text(_writing ? '正在保存…' : '保存计划'),
            ),
        ],
      ),
    );
  }
}
