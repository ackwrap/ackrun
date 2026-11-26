import 'package:flutter/material.dart';

import '../library_options_api.dart';
import '../management_api.dart';
import 'desktop_field.dart';
import 'source_widgets.dart';

typedef SubscriptionDraft = ({
  String name,
  String? url,
  LibrarySubscriptionOptions? options,
});

class SourceSubscriptionDialog extends StatefulWidget {
  const SourceSubscriptionDialog({
    super.key,
    this.existing,
    this.options,
    this.userAgents = const [],
    this.presetsUnavailable = false,
  });

  final DesktopSubscription? existing;
  final LibrarySubscriptionOptions? options;
  final List<LibraryUserAgent> userAgents;
  final bool presetsUnavailable;

  @override
  State<SourceSubscriptionDialog> createState() =>
      _SourceSubscriptionDialogState();
}

class _SourceSubscriptionDialogState extends State<SourceSubscriptionDialog> {
  final _form = GlobalKey<FormState>();
  final _url = TextEditingController();
  late final TextEditingController _name;
  late final TextEditingController _customAgent;
  late final TextEditingController _time;
  late final TextEditingController _timeout;
  late final Map<String, String> _presets;
  late SubscriptionSyncMode _mode;
  late String _agent;
  late int _weekday;
  late int _monthDay;
  bool _submitted = false;

  bool get _editing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
      text: sourceLabel(widget.existing?.name ?? '', ''),
    );
    const defaultAgent = LibrarySubscriptionOptions.defaultUserAgent;
    final options = widget.options ?? const LibrarySubscriptionOptions();
    _presets = {
      defaultAgent: 'Clash Meta',
      for (final preset in widget.userAgents) preset.value: preset.label,
    };
    _agent = _presets.containsKey(options.userAgent) ? options.userAgent : '';
    _customAgent = TextEditingController(
      text: _agent.isEmpty ? options.userAgent : '',
    );
    _mode = options.mode;
    _time = TextEditingController(
      text: options.time.isEmpty ? '00:00:00' : options.time,
    );
    _timeout = TextEditingController(text: '${options.timeoutSeconds}');
    _weekday = _mode == SubscriptionSyncMode.weekly
        ? options.day.clamp(1, 7)
        : 1;
    _monthDay = _mode == SubscriptionSyncMode.monthly
        ? options.day.clamp(1, 31)
        : 1;
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _customAgent.dispose();
    _time.dispose();
    _timeout.dispose();
    super.dispose();
  }

  String? _validateUrl(String? value) {
    final input = value?.trim() ?? '';
    if (input.isEmpty) return _editing ? null : '请输入订阅链接。';
    if (LibraryOptionsApi.normalizeSubscriptionUrl(input) == null) {
      return '请输入有效的 HTTP 或 HTTPS 链接。';
    }
    return null;
  }

  void _submit() {
    if (_submitted || !_form.currentState!.validate()) return;
    _submitted = true;
    final url = _url.text.trim();
    Navigator.of(context).pop<SubscriptionDraft>((
      name: _name.text.trim(),
      url: url.isEmpty ? null : url,
      options: widget.options == null
          ? null
          : LibrarySubscriptionOptions(
              userAgent: _agent.isEmpty ? _customAgent.text.trim() : _agent,
              mode: _mode,
              time: _mode == SubscriptionSyncMode.off ? '' : _time.text.trim(),
              day: switch (_mode) {
                SubscriptionSyncMode.weekly => _weekday,
                SubscriptionSyncMode.monthly => _monthDay,
                _ => 0,
              },
              timeoutSeconds: int.parse(_timeout.text.trim(), radix: 10),
            ),
    ));
  }

  Widget _select<T>({
    required String id,
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T> onChanged,
    String? helper,
    bool showLabel = true,
  }) => DesktopField(
    label: label,
    showLabel: showLabel,
    child: DropdownButtonFormField<T>(
      key: ValueKey(id),
      initialValue: value,
      isExpanded: true,
      style: Theme.of(context).textTheme.bodySmall,
      icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
      decoration: _input(helper: helper, select: true),
      items: items,
      onChanged: (value) {
        if (value != null) onChanged(value);
      },
    ),
  );

  InputDecoration _input({String? hint, String? helper, bool select = false}) =>
      InputDecoration(
        // Match the WebUI's 34 px control rhythm at normal text scale.
        // The native dropdown reserves a 24 px inner row. Inputs use the
        // line height instead, so their vertical padding differs.
        constraints: const BoxConstraints(minHeight: 34),
        contentPadding: EdgeInsets.symmetric(
          horizontal: 10,
          vertical: select ? 5 : 8,
        ),
        hintText: hint,
        hintStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.outline,
        ),
        helperText: helper,
        errorMaxLines: 2,
      );

  List<Widget> _optionFields(TextStyle? inputStyle) {
    final weekly = _mode == SubscriptionSyncMode.weekly;
    final monthly = _mode == SubscriptionSyncMode.monthly;
    final time = DesktopField(
      label: '同步时间',
      child: TextFormField(
        key: const ValueKey('subscription-sync-time'),
        controller: _time,
        style: inputStyle,
        autocorrect: false,
        textInputAction: TextInputAction.next,
        decoration: _input(hint: 'HH:mm:ss'),
        validator: (value) =>
            LibrarySubscriptionOptions.isClockTime(value?.trim() ?? '')
            ? null
            : '请输入有效的 24 小时时间，例如 03:30:00。',
      ),
    );
    final timeout = DesktopField(
      label: '同步超时（秒）',
      child: TextFormField(
        key: const ValueKey('subscription-sync-timeout'),
        controller: _timeout,
        style: inputStyle,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        onFieldSubmitted: (_) => _submit(),
        decoration: _input(),
        validator: (value) {
          final seconds = int.tryParse(value?.trim() ?? '', radix: 10);
          if (seconds != null &&
              LibrarySubscriptionOptions.isTimeout(seconds)) {
            return null;
          }
          return '同步超时须介于 5 和 300 秒之间。';
        },
      ),
    );
    return [
      _select<String>(
        id: 'subscription-user-agent',
        label: 'User-Agent',
        showLabel: false,
        value: _agent,
        helper: widget.presetsUnavailable ? '预设读取失败，仍可自定义。' : null,
        items: [
          for (final preset in _presets.entries)
            DropdownMenuItem(
              value: preset.key,
              child: Text(
                [
                  preset.value,
                  if (sourceLabel(preset.key, '') case final value
                      when value.isNotEmpty)
                    value,
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          const DropdownMenuItem(value: '', child: Text('自定义')),
        ],
        onChanged: (value) => setState(() => _agent = value),
      ),
      if (_agent.isEmpty)
        DesktopField(
          label: '自定义 User-Agent',
          child: TextFormField(
            key: const ValueKey('subscription-custom-agent'),
            controller: _customAgent,
            style: inputStyle,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.next,
            decoration: _input(),
            validator: (value) =>
                LibrarySubscriptionOptions.isUserAgent(value ?? '')
                ? null
                : '请输入有效的 User-Agent。',
          ),
        ),
      _select<SubscriptionSyncMode>(
        id: 'subscription-sync-mode',
        label: '同步周期',
        value: _mode,
        items: [
          for (final entry in _syncModes.entries)
            DropdownMenuItem(value: entry.key, child: Text(entry.value)),
        ],
        onChanged: (value) => setState(() => _mode = value),
      ),
      if (_mode != SubscriptionSyncMode.off) time,
      if (weekly || monthly)
        _select<int>(
          id: 'subscription-sync-${weekly ? 'weekday' : 'day'}',
          label: weekly ? '星期' : '每月日期',
          value: weekly ? _weekday : _monthDay,
          items: [
            for (var i = 1; i <= (weekly ? 7 : 31); i++)
              DropdownMenuItem(
                value: i,
                child: Text(weekly ? subscriptionWeekdays[i - 1] : '$i 日'),
              ),
          ],
          onChanged: (value) => setState(() {
            if (weekly) {
              _weekday = value;
            } else {
              _monthDay = value;
            }
          }),
        ),
      timeout,
      if (_mode != SubscriptionSyncMode.off)
        Text(
          '按服务端时区、以分钟为单位触发。',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final hasOptions = widget.options != null;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final inputStyle = theme.textTheme.bodySmall;
    final actionStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(52, 32),
      padding: const EdgeInsets.symmetric(horizontal: 11),
      shape: const StadiumBorder(),
      foregroundColor: colors.onSurface,
      backgroundColor: colors.surfaceContainer,
    );
    void close() => Navigator.of(context).pop();
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      constraints: const BoxConstraints(maxWidth: 520),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        key: const ValueKey('subscription-dialog-panel'),
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 20, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      namesRoute: true,
                      child: Text(
                        _editing ? '编辑订阅' : '添加订阅',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(32),
                      padding: const EdgeInsets.all(5),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: close,
                    icon: const Icon(Icons.close_rounded, size: 17),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 15,
                ),
                child: Form(
                  key: _form,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      DesktopField(
                        label: '订阅名称',
                        showLabel: false,
                        child: TextFormField(
                          key: const ValueKey('subscription-name'),
                          controller: _name,
                          style: inputStyle,
                          autofocus: true,
                          textInputAction: TextInputAction.next,
                          validator: (value) => (value?.trim().isEmpty ?? true)
                              ? '请输入订阅名称。'
                              : null,
                          decoration: _input(hint: '名称'),
                        ),
                      ),
                      DesktopField(
                        label: _editing ? '替换订阅链接（可选）' : '订阅链接',
                        showLabel: false,
                        child: TextFormField(
                          key: const ValueKey('subscription-url'),
                          controller: _url,
                          style: inputStyle,
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          keyboardType: TextInputType.url,
                          textInputAction: hasOptions
                              ? TextInputAction.next
                              : TextInputAction.done,
                          validator: _validateUrl,
                          onFieldSubmitted: hasOptions
                              ? null
                              : (_) => _submit(),
                          decoration: _input(
                            hint: _editing ? '留空保留原链接' : 'https://…',
                          ),
                        ),
                      ),
                      if (hasOptions) ..._optionFields(inputStyle),
                    ],
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: 8,
                overflowSpacing: 5,
                children: [
                  OutlinedButton(
                    onPressed: close,
                    style: actionStyle,
                    child: const Text('取消'),
                  ),
                  OutlinedButton(
                    onPressed: _submit,
                    style: actionStyle,
                    child: const Text('保存'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

const _syncModes = {
  SubscriptionSyncMode.off: '关闭自动同步',
  SubscriptionSyncMode.daily: '每天',
  SubscriptionSyncMode.weekly: '每周',
  SubscriptionSyncMode.monthly: '每月',
};

const subscriptionWeekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
