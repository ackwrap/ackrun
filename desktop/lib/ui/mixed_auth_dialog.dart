import 'dart:async';
import 'dart:math';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../desktop_settings_api.dart';

class MixedAuthDialog extends StatefulWidget {
  const MixedAuthDialog({
    super.key,
    required this.api,
    required this.mixedEnabled,
    required this.endpoint,
    required this.port,
    required this.canSave,
    required this.onSaved,
  });

  final DesktopSettingsApi api;
  final bool mixedEnabled;
  final Uri? endpoint;
  final int? port;
  final bool Function() canSave;
  final VoidCallback onSaved;

  @override
  State<MixedAuthDialog> createState() => _MixedAuthDialogState();
}

class _MixedAuthDialogState extends State<MixedAuthDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  MixedAuth? _saved;
  var _loading = false;
  var _saving = false;
  var _unverified = false;
  var _showPassword = false;
  String? _problem;

  MixedAuth get _draft =>
      (username: _username.text.trim(), password: _password.text);
  bool get _editable => _saved != null && !_loading && !_saving && !_unverified;
  bool get _dirty => _draft != _saved;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _setAuth(MixedAuth auth) {
    _saved = auth;
    _username.text = auth.username;
    _password.text = auth.password;
    _showPassword = false;
  }

  Future<void> _load() async {
    if (_loading || _saving) return;
    setState(() {
      _loading = true;
      _problem = null;
    });
    try {
      final value = await widget.api.getMixedAuth();
      if (!mounted) return;
      setState(() {
        _setAuth(value);
        _unverified = false;
      });
    } catch (_) {
      if (mounted) setState(() => _problem = '无法读取 Mixed 认证设置，请重试。');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (!_editable || !_dirty) return;
    if (!widget.canSave()) {
      setState(() => _problem = '连接或核心状态已变化，请关闭后重试。');
      return;
    }
    final input = _draft;
    if (mixedAuthError(input) case final error?) {
      setState(() => _problem = error);
      return;
    }
    setState(() {
      _saving = true;
      _showPassword = false;
      _problem = null;
    });
    try {
      final saved = await widget.api.saveMixedAuth(input);
      if (!mounted) return;
      setState(() => _setAuth(saved));
      widget.onSaved();
      AckwrapToastHost.show(
        context,
        saved.username.isEmpty ? '已关闭 Mixed 认证。' : 'Mixed 认证已保存并读回。',
        kind: AckwrapToastKind.success,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _unverified = true;
        _problem = '未能确认 Mixed 认证已保存，请重新加载核对后再修改。';
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _generate() {
    if (!_editable) return;
    try {
      final random = Random.secure();
      const alphabet =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
      String token(int length) => List.generate(
        length,
        (_) => alphabet[random.nextInt(alphabet.length)],
      ).join();
      setState(() {
        _username.text = 'u${token(6)}';
        _password.text = token(16);
        _problem = null;
      });
    } catch (_) {
      setState(() => _problem = '无法安全生成随机认证，请手动填写。');
    }
  }

  bool get _canCopy =>
      _editable &&
      !_dirty &&
      widget.mixedEnabled &&
      _saved!.username.isNotEmpty &&
      widget.endpoint != null &&
      widget.port != null &&
      widget.port! > 0 &&
      widget.port! <= 65535;

  Future<void> _copy() async {
    if (!_canCopy || !widget.canSave()) return;
    final auth = _saved!;
    final host = widget.endpoint!.host;
    final address = host.contains(':') ? '[$host]' : host;
    final user = Uri.encodeComponent(auth.username);
    final password = Uri.encodeComponent(auth.password);
    try {
      await Clipboard.setData(
        ClipboardData(text: 'http://$user:$password@$address:${widget.port}'),
      );
      if (mounted) AckwrapToastHost.show(context, 'Mixed 代理地址已复制。');
    } catch (_) {
      if (mounted) setState(() => _problem = '无法复制 Mixed 代理地址。');
    }
  }

  void _changed(String _) => setState(() => _problem = null);

  @override
  Widget build(BuildContext context) {
    final status = _loading
        ? '正在读取'
        : _saved == null || _unverified
        ? '状态未知'
        : !widget.mixedEnabled
        ? '当前入站不含 Mixed'
        : _saved!.username.isEmpty
        ? '未配置'
        : '已配置';
    final error = _problem;
    return PopScope(
      canPop: !_saving,
      child: AckwrapDialog(
        panelKey: const ValueKey('mixed-auth-dialog'),
        title: const Text('Mixed 代理认证'),
        closable: !_saving,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Text('HTTP / SOCKS 代理认证 · $status'),
            if (error != null)
              AckwrapNotice(
                message: error,
                isError: true,
                actionLabel: _saved == null || _unverified ? '重新加载' : null,
                onAction: _saved == null || _unverified ? _load : null,
              ),
            AckwrapFormColumns(
              columns: 2,
              minViewportWidth: 640,
              minColumnWidth: 176,
              children: [
                AckwrapField(
                  label: '用户名',
                  child: TextField(
                    key: const ValueKey('mixed-username'),
                    controller: _username,
                    enabled: _editable,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: _changed,
                  ),
                ),
                AckwrapField(
                  label: '密码',
                  child: TextField(
                    key: const ValueKey('mixed-password'),
                    controller: _password,
                    enabled: _editable,
                    obscureText: !_showPassword,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: _changed,
                    decoration: InputDecoration(
                      suffixIcon: IconButton(
                        icon: Icon(
                          _showPassword
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 16,
                        ),
                        tooltip: _showPassword ? '隐藏密码' : '显示密码',
                        onPressed: _editable
                            ? () =>
                                  setState(() => _showPassword = !_showPassword)
                            : null,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const Text('用户名和密码同时留空可关闭认证。此设置供受管 Mixed 配置使用，自定义配置以文件为准。'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapActionButton(
                  label: '生成随机认证',
                  icon: Icons.casino_outlined,
                  onPressed: _editable ? _generate : null,
                ),
                AckwrapActionButton(
                  label: '复制代理地址',
                  icon: Icons.content_copy_rounded,
                  onPressed: _canCopy ? _copy : null,
                ),
              ],
            ),
          ],
        ),
        actions: [
          AckwrapActionButton(
            label: '关闭',
            onPressed: _saving ? null : () => Navigator.pop(context),
          ),
          AckwrapActionButton(
            key: const ValueKey('mixed-save'),
            label: _saving ? '正在保存并核对…' : '保存认证',
            variant: AckwrapButtonVariant.primary,
            onPressed: _editable && _dirty ? _save : null,
          ),
        ],
      ),
    );
  }
}
