part of 'routing_page.dart';

class _GeoScheduleDialog extends StatefulWidget {
  const _GeoScheduleDialog({
    required this.asset,
    required this.save,
    required this.both,
  });
  final DesktopGeoAsset asset;
  final bool both;
  final Future<String?> Function(GeoUpdateSchedule, bool?, bool?) save;

  @override
  State<_GeoScheduleDialog> createState() => _GeoScheduleDialogState();
}

class _GeoScheduleDialogState extends State<_GeoScheduleDialog> {
  final _form = GlobalKey<FormState>();
  GeoUpdateSchedule get _original => widget.asset.schedule!;
  late String _mode = _original.mode;
  late bool _proxy = _original.useProxy;
  late bool? _catchUp = widget.asset.catchUp;
  late bool? _syncRules = widget.asset.syncRules;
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
    final error = await widget.save(draft, _catchUp, _syncRules);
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
      title: Text(
        widget.both
            ? strings.geoBoth
            : strings.autoupdate2(widget.asset.name.toString()),
      ),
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
                  label: strings.cycle,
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
                  label: strings.time,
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
                  label: strings.sundayDate,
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
            if (widget.both) Text(strings.geoPlanBoth),
            if (_syncRules != null)
              AckwrapCheckbox(
                label: strings.geoRefreshTags,
                inline: true,
                value: _syncRules!,
                onChanged: _saving
                    ? null
                    : (v) => setState(() => _syncRules = v),
              ),
            if (_catchUp != null)
              AckwrapCheckbox(
                label: strings.geoCatchUp,
                inline: true,
                value: _catchUp!,
                onChanged: _saving ? null : (v) => setState(() => _catchUp = v),
              ),
            if (!widget.both)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: AckwrapCheckbox(
                  label: strings.downloadProxy,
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
          label: strings.cancel,
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        AckwrapActionButton(
          key: const ValueKey('geo-schedule-save'),
          label: _saving ? strings.saving3 : strings.save,
          variant: AckwrapButtonVariant.successAction,
          onPressed: _saving ? null : _save,
        ),
      ],
    ),
  );
}
