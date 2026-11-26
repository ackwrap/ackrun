import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../library_options_api.dart';
import '../management_api.dart';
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
    required ValueChanged<T>? onChanged,
    String? helper,
    bool showLabel = true,
  }) => AckwrapSelect<T>(
    fieldKey: ValueKey(id),
    label: label,
    showLabel: showLabel,
    value: value,
    helperText: helper,
    disabledForeground: AckwrapTokens.of(context).dark
        ? null
        : AckwrapTokens.of(context).text,
    items: items,
    onChanged: onChanged == null
        ? null
        : (value) {
            if (value != null) onChanged(value);
          },
  );

  List<Widget> _optionFields() {
    final weekly = _mode == SubscriptionSyncMode.weekly;
    final monthly = _mode == SubscriptionSyncMode.monthly;
    final off = _mode == SubscriptionSyncMode.off;
    final time = AckwrapField(
      label: '时间',
      child: Tooltip(
        message: '按服务端时区、以分钟为单位触发',
        child: TextFormField(
          key: const ValueKey('subscription-sync-time'),
          controller: _time,
          enabled: !off,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            hintText: 'HH:mm:ss',
            errorMaxLines: 2,
          ),
          validator: (value) =>
              off || LibrarySubscriptionOptions.isClockTime(value?.trim() ?? '')
              ? null
              : '请输入有效的 24 小时时间，例如 03:30:00。',
        ),
      ),
    );
    final timeout = AckwrapField(
      label: '同步超时（秒）',
      showLabel: false,
      child: Tooltip(
        message: '同步超时（秒）',
        excludeFromSemantics: true,
        child: TextFormField(
          key: const ValueKey('subscription-sync-timeout'),
          controller: _timeout,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            hintText: '同步超时（秒）',
            errorMaxLines: 2,
          ),
          validator: (value) {
            final seconds = int.tryParse(value?.trim() ?? '', radix: 10);
            if (seconds != null &&
                LibrarySubscriptionOptions.isTimeout(seconds)) {
              return null;
            }
            return '同步超时须介于 5 和 300 秒之间。';
          },
        ),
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
                ].join(' - '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          const DropdownMenuItem(value: '', child: Text('自定义')),
        ],
        onChanged: (value) => setState(() => _agent = value),
      ),
      if (_agent.isEmpty)
        AckwrapField(
          label: '自定义 User-Agent',
          showLabel: false,
          child: TextFormField(
            key: const ValueKey('subscription-custom-agent'),
            controller: _customAgent,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              hintText: '自定义 User-Agent',
              errorMaxLines: 2,
            ),
            validator: (value) =>
                LibrarySubscriptionOptions.isUserAgent(value ?? '')
                ? null
                : '请输入有效的 User-Agent。',
          ),
        ),
      AckwrapFormColumns(
        columns: 3,
        children: [
          _select<SubscriptionSyncMode>(
            id: 'subscription-sync-mode',
            label: '周期',
            value: _mode,
            items: [
              for (final entry in _syncModes.entries)
                DropdownMenuItem(value: entry.key, child: Text(entry.value)),
            ],
            onChanged: (value) => setState(() => _mode = value),
          ),
          time,
          _select<int>(
            id: 'subscription-sync-${monthly ? 'day' : 'weekday'}',
            label: monthly ? '每月' : '每周',
            value: monthly ? _monthDay : _weekday,
            items: [
              for (var i = 1; i <= (monthly ? 31 : 7); i++)
                DropdownMenuItem(
                  value: i,
                  child: Text(monthly ? '$i 号' : subscriptionWeekdays[i - 1]),
                ),
            ],
            onChanged: !weekly && !monthly
                ? null
                : (value) => setState(() {
                    if (monthly) {
                      _monthDay = value;
                    } else {
                      _weekday = value;
                    }
                  }),
          ),
        ],
      ),
      timeout,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final hasOptions = widget.options != null;
    final actionStyle =
        ackwrapButtonStyle(context, size: AckwrapButtonSize.action).copyWith(
          minimumSize: WidgetStatePropertyAll(
            Size(52, AckwrapTokens.of(context).controlHeight(32)),
          ),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          ),
        );
    return AckwrapDialog(
      focusClose: true,
      reserveScrollbarSpace: true,
      panelKey: const ValueKey('subscription-dialog-panel'),
      title: Text(_editing ? '编辑订阅' : '添加订阅'),
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            AckwrapField(
              label: '订阅名称',
              showLabel: false,
              child: TextFormField(
                key: const ValueKey('subscription-name'),
                controller: _name,
                textInputAction: TextInputAction.next,
                validator: (value) =>
                    (value?.trim().isEmpty ?? true) ? '请输入订阅名称。' : null,
                decoration: const InputDecoration(
                  hintText: '名称',
                  errorMaxLines: 2,
                ),
              ),
            ),
            AckwrapField(
              label: _editing ? '替换订阅链接（可选）' : '订阅链接',
              showLabel: false,
              child: TextFormField(
                key: const ValueKey('subscription-url'),
                controller: _url,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                keyboardType: TextInputType.url,
                textInputAction: hasOptions
                    ? TextInputAction.next
                    : TextInputAction.done,
                validator: _validateUrl,
                onFieldSubmitted: hasOptions ? null : (_) => _submit(),
                decoration: InputDecoration(
                  hintText: _editing ? '留空保留原链接' : 'https://...',
                  errorMaxLines: 2,
                ),
              ),
            ),
            if (hasOptions) ..._optionFields(),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          style: actionStyle,
          child: const Text('取消'),
        ),
        OutlinedButton(
          onPressed: _submit,
          style: actionStyle,
          child: const Text('保存'),
        ),
      ],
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
