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

  List<Widget> _optionFields() {
    final weekly = _mode == SubscriptionSyncMode.weekly;
    final monthly = _mode == SubscriptionSyncMode.monthly;
    return [
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        key: const ValueKey('subscription-user-agent'),
        initialValue: _agent,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: 'User-Agent',
          border: const OutlineInputBorder(),
          helperText: widget.presetsUnavailable ? '预设读取失败，仍可自定义。' : null,
        ),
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
                overflow: TextOverflow.ellipsis,
              ),
            ),
          const DropdownMenuItem(value: '', child: Text('自定义')),
        ],
        onChanged: (value) => setState(() => _agent = value!),
      ),
      if (_agent.isEmpty) ...[
        const SizedBox(height: 12),
        TextFormField(
          key: const ValueKey('subscription-custom-agent'),
          controller: _customAgent,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            labelText: '自定义 User-Agent',
            border: OutlineInputBorder(),
          ),
          validator: (value) =>
              LibrarySubscriptionOptions.isUserAgent(value ?? '')
              ? null
              : '请输入有效的 User-Agent。',
        ),
      ],
      const SizedBox(height: 12),
      DropdownButtonFormField<SubscriptionSyncMode>(
        key: const ValueKey('subscription-sync-mode'),
        initialValue: _mode,
        decoration: const InputDecoration(
          labelText: '同步周期',
          border: OutlineInputBorder(),
        ),
        items: [
          for (final entry in _syncModes.entries)
            DropdownMenuItem(value: entry.key, child: Text(entry.value)),
        ],
        onChanged: (value) => setState(() => _mode = value!),
      ),
      if (_mode != SubscriptionSyncMode.off) ...[
        const SizedBox(height: 12),
        TextFormField(
          key: const ValueKey('subscription-sync-time'),
          controller: _time,
          autocorrect: false,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            labelText: '同步时间（HH:mm:ss）',
            helperText: '使用服务端时区；定时任务按分钟触发。',
            helperMaxLines: 2,
            border: OutlineInputBorder(),
          ),
          validator: (value) =>
              LibrarySubscriptionOptions.isClockTime(value?.trim() ?? '')
              ? null
              : '请输入有效的 24 小时时间，例如 03:30:00。',
        ),
      ],
      if (weekly || monthly) ...[
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          key: ValueKey('subscription-sync-${weekly ? 'weekday' : 'day'}'),
          initialValue: weekly ? _weekday : _monthDay,
          decoration: InputDecoration(
            labelText: weekly ? '每周星期' : '每月日期',
            border: const OutlineInputBorder(),
          ),
          items: [
            for (var i = 1; i <= (weekly ? 7 : 31); i++)
              DropdownMenuItem(
                value: i,
                child: Text(weekly ? subscriptionWeekdays[i - 1] : '$i 日'),
              ),
          ],
          onChanged: (value) => setState(() {
            if (weekly) {
              _weekday = value!;
            } else {
              _monthDay = value!;
            }
          }),
        ),
      ],
      const SizedBox(height: 12),
      TextFormField(
        key: const ValueKey('subscription-sync-timeout'),
        controller: _timeout,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        onFieldSubmitted: (_) => _submit(),
        decoration: const InputDecoration(
          labelText: '同步超时（秒）',
          border: OutlineInputBorder(),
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
    ];
  }

  @override
  Widget build(BuildContext context) {
    final hasOptions = widget.options != null;
    return AlertDialog(
      scrollable: true,
      title: Text(_editing ? '编辑订阅' : '添加订阅'),
      content: SizedBox(
        width: 420,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const ValueKey('subscription-name'),
                controller: _name,
                autofocus: true,
                textInputAction: TextInputAction.next,
                validator: (value) =>
                    (value?.trim().isEmpty ?? true) ? '请输入订阅名称。' : null,
                decoration: const InputDecoration(
                  labelText: '订阅名称',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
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
                  labelText: _editing ? '替换订阅链接（可选）' : '订阅链接',
                  helperText: _editing ? '留空保留原链接。' : '输入内容将被遮掩。',
                  border: const OutlineInputBorder(),
                  errorMaxLines: 2,
                ),
              ),
              if (hasOptions) ..._optionFields(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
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
