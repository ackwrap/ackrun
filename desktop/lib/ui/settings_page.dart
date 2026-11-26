import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../desktop_settings_api.dart';
import 'desktop_session.dart' show describeEndpoint;

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.api,
    required this.endpoint,
    required this.onConnection,
    this.refreshRevision = 0,
  });

  final DesktopSettingsApi? api;
  final Uri? endpoint;
  final VoidCallback onConnection;
  final int refreshRevision;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Future<NtpSettings>? _ntp;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _ntp = widget.api?.getNtp();
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.api != widget.api ||
        oldWidget.refreshRevision != widget.refreshRevision) {
      _ntp = widget.api?.getNtp();
    }
  }

  Future<void> _editNtp(DesktopSettingsApi api, NtpSettings current) async {
    if (_editing) return;
    setState(() => _editing = true);
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _NtpDialog(
        api: api,
        initial: current,
        canSave: () => mounted && identical(widget.api, api),
      ),
    );
    if (!mounted) return;
    final stillCurrent = identical(widget.api, api);
    setState(() {
      _editing = false;
      if (saved == true && stillCurrent) _ntp = api.getNtp();
    });
    if (saved == true && stillCurrent) {
      AckwrapToastHost.show(
        context,
        'NTP 设置已保存，下次生成配置时使用。',
        kind: AckwrapToastKind.success,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final api = widget.api;
    final endpoint = widget.endpoint;
    final cards = [
      _SettingCard(
        title: '本机连接',
        icon: Icons.settings_ethernet_rounded,
        description: '仅允许本机环回地址，管理 Token 不会写入磁盘。',
        children: [
          Text(endpoint == null ? '未设置管理地址' : describeEndpoint(endpoint)),
          OutlinedButton(
            onPressed: widget.onConnection,
            child: const Text('连接设置'),
          ),
        ],
      ),
      _SettingCard(
        title: 'NTP 时间同步',
        icon: Icons.schedule_rounded,
        description: '设置 sing-box 的时间同步。保存不会重载核心或更改系统时间。',
        children: [
          if (api == null)
            const Text('连接本机服务后可管理。')
          else
            FutureBuilder<NtpSettings>(
              future: _ntp,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const LinearProgressIndicator(
                    semanticsLabel: '正在读取 NTP 设置',
                  );
                }
                final value = snapshot.data;
                if (snapshot.hasError || value == null) {
                  return AckwrapNotice(
                    message: '无法读取 NTP 设置，请检查服务版本或重试。',
                    isError: true,
                    actionLabel: '重试',
                    onAction: () => setState(() => _ntp = api.getNtp()),
                  );
                }
                return Wrap(
                  spacing: 12,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      value.enabled ? '已启用 · 每 ${value.interval} 同步' : '未启用',
                    ),
                    OutlinedButton(
                      onPressed: _editing ? null : () => _editNtp(api, value),
                      child: const Text('编辑 NTP'),
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) => ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
        children: [
          Text('常规设置', style: theme.textTheme.titleMedium),
          const SizedBox(height: 10),
          if (constraints.maxWidth >= 790)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: cards[0]),
                const SizedBox(width: 14),
                Expanded(child: cards[1]),
              ],
            )
          else ...[
            cards[0],
            const SizedBox(height: 12),
            cards[1],
          ],
        ],
      ),
    );
  }
}

class _SettingCard extends StatelessWidget {
  const _SettingCard({
    required this.title,
    required this.icon,
    required this.description,
    required this.children,
  });

  final String title, description;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(15),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            for (final child in children) ...[
              const SizedBox(height: 10),
              child,
            ],
          ],
        ),
      ),
    );
  }
}

class _NtpDialog extends StatefulWidget {
  const _NtpDialog({
    required this.api,
    required this.initial,
    required this.canSave,
  });

  final DesktopSettingsApi api;
  final NtpSettings initial;
  final bool Function() canSave;

  @override
  State<_NtpDialog> createState() => _NtpDialogState();
}

class _NtpDialogState extends State<_NtpDialog> {
  final _form = GlobalKey<FormState>();
  late final _host = TextEditingController(text: widget.initial.server);
  late final _port = TextEditingController(text: '${widget.initial.port}');
  late final _interval = TextEditingController(text: widget.initial.interval);
  late var _enabled = widget.initial.enabled;
  late var _detour = widget.initial.detour;
  var _busy = false;
  String? _error;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _interval.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    if (!widget.canSave()) {
      setState(() => _error = '连接已变化，请关闭此窗口并重新读取。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final current = widget.initial;
    try {
      await widget.api.setNtp((
        enabled: _enabled,
        server: _enabled ? _host.text.trim() : current.server,
        port: _enabled ? int.parse(_port.text.trim()) : current.port,
        interval: _enabled ? _interval.text.trim() : current.interval,
        detour: _enabled ? _detour : current.detour,
      ));
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '未能确认 NTP 设置已保存，请检查连接后重试。';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AckwrapDialog(
      closable: !_busy,
      title: const Text('编辑 NTP 设置'),
      content: SizedBox(
        width: 390,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AckwrapCheckbox(
                label: '启用时间同步',
                value: _enabled,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _enabled = value),
              ),
              if (_enabled)
                AckwrapFormColumns(
                  columns: 2,
                  children: [
                    AckwrapField(
                      label: 'NTP 服务器',
                      child: TextFormField(
                        controller: _host,
                        enabled: !_busy,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(253),
                        ],
                        decoration: const InputDecoration(errorMaxLines: 2),
                        validator: (value) =>
                            DesktopSettingsApi.validNtpHost(value?.trim() ?? '')
                            ? null
                            : '请输入主机名或 IP，不含端口或 URL。',
                      ),
                    ),
                    AckwrapField(
                      label: '端口',
                      child: TextFormField(
                        controller: _port,
                        enabled: !_busy,
                        keyboardType: TextInputType.number,
                        inputFormatters: [LengthLimitingTextInputFormatter(5)],
                        decoration: const InputDecoration(errorMaxLines: 2),
                        validator: (value) {
                          final port = int.tryParse(value?.trim() ?? '');
                          return port != null && port >= 1 && port <= 65535
                              ? null
                              : '请输入 1–65535 之间的端口。';
                        },
                      ),
                    ),
                    AckwrapField(
                      label: '同步间隔',
                      child: TextFormField(
                        controller: _interval,
                        enabled: !_busy,
                        inputFormatters: [LengthLimitingTextInputFormatter(24)],
                        decoration: const InputDecoration(
                          hintText: '如 30m、1h',
                          errorMaxLines: 2,
                        ),
                        validator: (value) =>
                            DesktopSettingsApi.validNtpInterval(
                              value?.trim() ?? '',
                            )
                            ? null
                            : '请输入有效间隔，如 30m 或 1h。',
                      ),
                    ),
                    AckwrapSelect<String>(
                      value: _detour,
                      label: '出站策略',
                      items: const [
                        DropdownMenuItem(
                          value: 'direct',
                          child: Text('direct - 直连'),
                        ),
                        DropdownMenuItem(
                          value: 'proxy',
                          child: Text('proxy - 代理'),
                        ),
                      ],
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _detour = value!),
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
      ),
      actions: [
        OutlinedButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? '正在保存…' : '保存 NTP 设置'),
        ),
      ],
    ),
  );
}
