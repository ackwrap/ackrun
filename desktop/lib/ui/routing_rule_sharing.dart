part of 'routing_page.dart';

class _RuleImportReadbackFailed implements Exception {
  const _RuleImportReadbackFailed();
}

class _RuleImportDialog extends StatefulWidget {
  const _RuleImportDialog({required this.commit});

  final Future<RuleImportResult> Function(String code) commit;

  @override
  State<_RuleImportDialog> createState() => _RuleImportDialogState();
}

class _RuleImportDialogState extends State<_RuleImportDialog> {
  final _code = TextEditingController();
  bool _importing = false, _needsReadback = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !_importing && !_needsReadback && _code.text.trim().isNotEmpty;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final code = _code.text;
    if (ruleImportCodeError(code) case final error?) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      final result = await widget.commit(code);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      Navigator.of(context).pop(result);
    } catch (error) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final httpStatus = error is ApiException ? error.statusCode : null;
      final message = switch (error) {
        _RuleImportReadbackFailed() => strings.serviceConfirmsImportButListRead,
        ApiException(statusCode: 400) =>
          strings.ruleImportFailedCheckFormatVersion,
        ApiException(statusCode: 413) => strings.ruleImportFailedShareSizeToo,
        _ => _safeRoutingError(error, strings.ruleImportUnconfirmed),
      };
      setState(() {
        _error = message;
        _needsReadback = httpStatus == null || httpStatus >= 500;
        _importing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    return PopScope<RuleImportResult>(
      canPop: !_importing,
      child: AckwrapDialog(
        panelKey: const ValueKey('routing-import-dialog'),
        title: Text(strings.importRuleSharingCode),
        size: AckwrapDialogSize.large,
        closable: !_importing,
        focusClose: true,
        reserveScrollbarSpace: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Text(
              strings.importsUpdateRulesByNameAdd,
              style: text.bodySmall?.copyWith(
                color: t.secondary,
                height: 5 / 3,
              ),
            ),
            AckwrapField(
              label: strings.base64RulesSharingCode,
              showLabel: false,
              child: SizedBox(
                height: 224,
                child: TextField(
                  key: const ValueKey('routing-import-code'),
                  controller: _code,
                  readOnly: _importing || _needsReadback,
                  expands: true,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textAlignVertical: TextAlignVertical.top,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  onChanged: (_) => setState(() => _error = null),
                  style: text.bodySmall?.copyWith(fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    hintText: strings.pasteBase64RuleSharingCode,
                  ),
                ),
              ),
            ),
            if (_error case final message?)
              AckwrapNotice(message: message, isError: true),
          ],
        ),
        actions: [
          AckwrapActionButton(
            label: _needsReadback ? strings.close : strings.cancel,
            onPressed: _importing ? null : () => Navigator.of(context).pop(),
          ),
          AckwrapActionButton(
            key: const ValueKey('routing-import-submit'),
            label: _importing ? strings.importing : strings.importAndMerge,
            icon: Icons.file_upload_outlined,
            variant: AckwrapButtonVariant.successAction,
            onPressed: _canSubmit ? _submit : null,
          ),
        ],
      ),
    );
  }
}
