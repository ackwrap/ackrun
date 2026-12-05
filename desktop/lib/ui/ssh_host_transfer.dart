part of 'ssh_hosts_page.dart';

class _SshHostTransferDialog extends StatefulWidget {
  const _SshHostTransferDialog({
    required this.api,
    required this.hosts,
    required this.active,
    required this.onUncertainImport,
  });

  final SshHostsApi api;
  final List<SshHost> hosts;
  final bool Function() active;
  final VoidCallback onUncertainImport;

  @override
  State<_SshHostTransferDialog> createState() => _SshHostTransferDialogState();
}

class _SshHostTransferDialogState extends State<_SshHostTransferDialog> {
  final _input = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false, _needsReview = false, _copied = false;
  String? _error, _code;

  bool get _sharing => widget.hosts.isNotEmpty;
  bool get _active => mounted && widget.active();

  @override
  void dispose() {
    _input.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _needsReview || !_active) return;
    final password = _password.text;
    final input = _input.text.trim();
    final invalid =
        sshSharePasswordError(password) ??
        (_sharing
            ? (password == _confirm.text
                  ? null
                  : strings.sharingPasswordEnteredTwiceInconsistent)
            : sshShareCodeError(input));
    setState(() {
      _error = invalid;
      _busy = invalid == null;
    });
    if (invalid != null) return;
    try {
      if (_sharing) {
        final ids = widget.hosts.map((host) => host.id).toList(growable: false);
        final code = await widget.api.shareHosts(ids, password);
        if (!_active) return;
        setState(() {
          _code = code;
          _password.clear();
          _confirm.clear();
        });
      } else {
        final result = await widget.api.importHosts(input, password);
        if (mounted &&
            widget.active() &&
            ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, result);
        }
      }
    } catch (error) {
      if (!_active) return;
      final status = error is ApiException ? error.statusCode : null;
      final uncertain = !_sharing && (status == null || status >= 500);
      setState(() {
        _needsReview = uncertain;
        _error = uncertain
            ? strings.couldNotConfirmImportResultClose
            : advancedToolError(error);
      });
      if (uncertain) widget.onUncertainImport();
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    final code = _code;
    if (_busy || code == null || !_active) return;
    setState(() {
      _busy = true;
      _error = null;
      _copied = false;
    });
    try {
      await Clipboard.setData(ClipboardData(text: code));
      if (_active) setState(() => _copied = true);
    } catch (_) {
      if (_active) setState(() => _error = strings.copyToClipboardFailed);
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final issued = _code != null;
    final editable = !_busy && !_needsReview;
    final hosts = widget.hosts;
    return PopScope<SshHostImportResult>(
      canPop: !_busy,
      child: AckwrapDialog(
        title: Text(
          _sharing ? strings.encryptedSharingSshHost : strings.importSshHost,
        ),
        size: AckwrapDialogSize.medium,
        closable: !_busy,
        focusClose: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            if (_sharing)
              Text(
                hosts.length == 1
                    ? hosts.single.name
                    : strings.selectedHost(
                        hosts.length.toString(),
                        (hosts.take(3).map((host) => host.name).join('、'))
                            .toString(),
                        (hosts.length > 3 ? strings.wait : '').toString(),
                      ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            Text(strings.shareCodeContainsHostAndConnection),
            if (issued)
              Text(
                _copied
                    ? strings.encryptionSharingCodeHasBeenCopied
                    : strings.shareCodeGeneratedAndCanBe,
              )
            else ...[
              if (!_sharing)
                AckwrapField(
                  label: strings.sshHostSharingCode,
                  child: TextField(
                    key: const ValueKey('ssh-import-code'),
                    controller: _input,
                    enabled: editable,
                    maxLines: 4,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    inputFormatters: [
                      LengthLimitingTextInputFormatter(maxSshShareCodeLength),
                    ],
                    decoration: InputDecoration(
                      hintText: strings.pasteShareCodeStartingWithAckwrap,
                    ),
                  ),
                ),
              advancedTextField(
                strings.sharingPassword,
                _password,
                enabled: editable,
                secret: true,
                hint: strings.atLeast8Characters,
              ),
              if (_sharing)
                advancedTextField(
                  strings.confirmSharedPassword,
                  _confirm,
                  enabled: editable,
                  secret: true,
                ),
            ],
            if (_error case final error?)
              AckwrapNotice(message: error, isError: true),
          ],
        ),
        actions: [
          AckwrapActionButton(
            label: strings.close,
            onPressed: _busy ? null : () => Navigator.pop(context),
          ),
          AckwrapActionButton(
            label: _busy
                ? strings.working
                : issued
                ? strings.copySharingCode
                : _sharing
                ? strings.generateShareCode
                : strings.decryptImport,
            icon: issued ? Icons.copy_outlined : null,
            variant: AckwrapButtonVariant.primary,
            onPressed: !editable
                ? null
                : issued
                ? _copy
                : _submit,
          ),
        ],
      ),
    );
  }
}
