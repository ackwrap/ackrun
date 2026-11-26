import 'package:flutter/material.dart';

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
      title: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Padding(
              padding: const EdgeInsets.all(9),
              child: Icon(
                Icons.settings_ethernet_rounded,
                size: 20,
                color: colors.onPrimaryContainer,
              ),
            ),
          ),
          const SizedBox(width: 10),
          const Flexible(child: Text('本机服务连接')),
        ],
      ),
      content: SizedBox(
        width: 390,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '填管理端口，不是 Mixed 代理端口。地址和 Token 只在当前会话使用。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              TextFormField(
                controller: _endpoint,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                validator: _validateAddress,
                decoration: const InputDecoration(
                  labelText: '管理地址',
                  hintText: 'http://127.0.0.1:18080',
                  border: OutlineInputBorder(),
                  errorMaxLines: 3,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _token,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                decoration: const InputDecoration(
                  labelText: 'API Token（可选）',
                  helperText: '留空则不发送 Token。',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('连接')),
      ],
    );
  }
}
