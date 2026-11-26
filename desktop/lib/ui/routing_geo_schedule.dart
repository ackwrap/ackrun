part of 'routing_page.dart';

class _GeoScheduleDialog extends StatefulWidget {
  const _GeoScheduleDialog({required this.asset, required this.save});
  final DesktopGeoAsset asset;
  final Future<String?> Function(GeoUpdateSchedule) save;

  @override
  State<_GeoScheduleDialog> createState() => _GeoScheduleDialogState();
}

class _GeoScheduleDialogState extends State<_GeoScheduleDialog> {
  final _form = GlobalKey<FormState>();
  GeoUpdateSchedule get _original => widget.asset.schedule!;
  late String _mode = _original.mode;
  late bool _proxy = _original.useProxy;
  late final _time = TextEditingController(
    text: _original.time.isEmpty ? '03:30:00' : _original.time,
  );
  late final _day = TextEditingController(text: '${_original.day}');
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _time.dispose();
    _day.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    final time = _time.text.trim();
    final draft = (
      mode: _mode,
      time: time.isEmpty && _mode != 'off' ? '03:30:00' : time,
      day: int.tryParse(_day.text.trim()) ?? 0,
      useProxy: _proxy,
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.save(draft);
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_saving,
    child: AckwrapDialog(
      panelKey: const ValueKey('geo-schedule-dialog'),
      title: Text('${widget.asset.name} 自动更新'),
      width: 576,
      closable: !_saving,
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            AckwrapFormColumns(
              columns: 3,
              children: [
                AckwrapSelect<String>(
                  fieldKey: const ValueKey('geo-schedule-mode'),
                  label: '周期',
                  value: _mode,
                  items: [
                    for (final mode in ruleSubscriptionSyncModes)
                      DropdownMenuItem(value: mode, child: Text(mode)),
                  ],
                  onChanged: _saving
                      ? null
                      : (value) {
                          if (value != null) setState(() => _mode = value);
                        },
                ),
                AckwrapField(
                  label: '时间',
                  child: TextFormField(
                    key: const ValueKey('geo-schedule-time'),
                    controller: _time,
                    enabled: !_saving,
                    keyboardType: TextInputType.datetime,
                    decoration: const InputDecoration(
                      hintText: '03:30:00',
                      errorMaxLines: 2,
                    ),
                    validator: (text) =>
                        validateRuleSubscriptionTime(text ?? ''),
                  ),
                ),
                AckwrapField(
                  label: '星期/日期',
                  child: TextFormField(
                    key: const ValueKey('geo-schedule-day'),
                    controller: _day,
                    enabled: !_saving,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(errorMaxLines: 2),
                    validator: (text) => validateRuleSubscriptionDay(
                      _mode,
                      int.tryParse(text?.trim() ?? ''),
                    ),
                  ),
                ),
              ],
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AckwrapCheckbox(
                label: '下载走代理',
                inline: true,
                value: _proxy,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _proxy = value),
              ),
            ),
            if (_error case final error?)
              AckwrapNotice(message: error, isError: true),
          ],
        ),
      ),
      actions: [
        AckwrapActionButton(
          label: '取消',
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          key: const ValueKey('geo-schedule-save'),
          label: _saving ? '保存中…' : '保存',
          variant: AckwrapButtonVariant.successAction,
          onPressed: _saving ? null : _save,
        ),
      ],
    ),
  );
}
