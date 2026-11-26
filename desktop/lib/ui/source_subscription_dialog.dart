import 'package:flutter/material.dart';

import '../management_api.dart';
import 'source_widgets.dart';

typedef SubscriptionDraft = ({String name, String? url});

class SourceSubscriptionDialog extends StatefulWidget {
  const SourceSubscriptionDialog({super.key, this.existing});

  final DesktopSubscription? existing;

  @override
  State<SourceSubscriptionDialog> createState() =>
      _SourceSubscriptionDialogState();
}

class _SourceSubscriptionDialogState extends State<SourceSubscriptionDialog> {
  final _form = GlobalKey<FormState>();
  final _url = TextEditingController();
  late final TextEditingController _name;
  bool _submitted = false;

  bool get _editing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
      text: sourceLabel(widget.existing?.name ?? '', ''),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  String? _validateUrl(String? value) {
    final input = value?.trim() ?? '';
    if (input.isEmpty) return _editing ? null : '请输入订阅链接。';
    final uri = Uri.tryParse(input);
    if (uri == null ||
        !(uri.isScheme('https') || uri.isScheme('http')) ||
        uri.host.isEmpty ||
        input.contains(RegExp(r'\s'))) {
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
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(_editing ? '编辑订阅' : '添加订阅'),
      content: SizedBox(
        width: 384,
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
                textInputAction: TextInputAction.done,
                validator: _validateUrl,
                onFieldSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: _editing ? '替换订阅链接（可选）' : '订阅链接',
                  helperText: _editing ? '留空保留原链接。' : '输入内容将被遮掩。',
                  border: const OutlineInputBorder(),
                  errorMaxLines: 2,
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
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}
