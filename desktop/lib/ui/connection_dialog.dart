import 'package:flutter/material.dart';

import 'desktop_field.dart';
import 'desktop_session.dart';

typedef ConnectionSettings = ({Uri endpoint, String? token});

class ConnectionDialog extends StatefulWidget {
  const ConnectionDialog({super.key, required this.endpoint});

  final Uri? endpoint;

  @override
  State<ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<ConnectionDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _endpoint;
  final _token = TextEditingController();

  @override
  void initState() {
    super.initState();
    final endpoint = widget.endpoint;
    _endpoint = TextEditingController(
      text: endpoint == null ? '' : describeEndpoint(endpoint),
    );
  }

  @override
  void dispose() {
    _endpoint.dispose();
    _token.dispose();
    super.dispose();
  }

  String? _validateAddress(String? input) {
    try {
      parseDesktopEndpoint(input ?? '');
      return null;
    } on EndpointError catch (error) {
      return error.message;
    }
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    final token = _token.text.trim();
    Navigator.of(context).pop<ConnectionSettings>((
      endpoint: parseDesktopEndpoint(_endpoint.text),
      token: token.isEmpty ? null : token,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      titlePadding: const EdgeInsets.fromLTRB(22, 18, 22, 0),
      contentPadding: const EdgeInsets.fromLTRB(22, 16, 22, 9),
      title: const Text('本机服务连接'),
      content: SizedBox(
        width: 390,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Text(
                '填管理端口，不是 Mixed 代理端口。地址和 Token 只在当前会话使用。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              DesktopField(
                label: '管理地址',
                child: TextFormField(
                  controller: _endpoint,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.next,
                  validator: _validateAddress,
                  decoration: const InputDecoration(
                    hintText: 'http://127.0.0.1:18080',
                    errorMaxLines: 3,
                  ),
                ),
              ),
              DesktopField(
                label: 'API Token（可选）',
                child: TextFormField(
                  controller: _token,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  decoration: const InputDecoration(hintText: '留空则不发送 Token'),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            foregroundColor: colors.onSurfaceVariant,
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('连接')),
      ],
    );
  }
}
