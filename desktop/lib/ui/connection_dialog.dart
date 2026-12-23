import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'desktop_session.dart';
import '../l10n/desktop_language.dart';

typedef ConnectionSettings = ({Uri? endpoint, String? token});

class ConnectionDialog extends StatefulWidget {
  const ConnectionDialog({
    super.key,
    required this.endpoint,
    this.allowManagedService = false,
    this.useManagedService = false,
  });

  final Uri? endpoint;
  final bool allowManagedService;
  final bool useManagedService;

  @override
  State<ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<ConnectionDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _endpoint;
  final _token = TextEditingController();
  late bool _managed = widget.useManagedService;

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
    final token = _managed ? '' : _token.text.trim();
    Navigator.of(context).pop<ConnectionSettings>((
      endpoint: _managed ? null : parseDesktopEndpoint(_endpoint.text),
      token: token.isEmpty ? null : token,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AckwrapDialog(
      size: AckwrapDialogSize.small,
      title: Text(strings.thisServerConnected),
      content: SizedBox(
        width: 390,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (widget.allowManagedService)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(strings.discoverManagedService),
                  value: _managed,
                  onChanged: (enabled) => setState(() => _managed = enabled!),
                ),
              Text(
                _managed
                    ? strings.managedServiceAddress
                    : strings.fillsManagementPortNotMixedProxy,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              if (_managed && widget.useManagedService)
                if (widget.endpoint case final address?)
                  SelectableText(describeEndpoint(address)),
              if (!_managed)
                AckwrapField(
                  label: strings.manageAddresses,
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
              if (!_managed)
                AckwrapField(
                  label: strings.apiTokenOptional,
                  child: TextFormField(
                    controller: _token,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
                    decoration: InputDecoration(
                      hintText: strings.leaveSpaceAndDonTSend,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(strings.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(strings.connection)),
      ],
    );
  }
}
