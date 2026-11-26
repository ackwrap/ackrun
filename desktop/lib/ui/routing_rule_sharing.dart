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
        _RuleImportReadbackFailed() => '服务已确认导入，但列表读取失败。请关闭弹窗后核对草稿，不要重复导入。',
        ApiException(statusCode: 400) => '规则导入失败：请检查分享码的格式、版本或规则内容。',
        ApiException(statusCode: 413) => '规则导入失败：分享码过大。',
        _ => _safeRoutingError(error, '未能确认规则导入结果，请关闭弹窗后核对草稿。'),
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
        title: const Text('导入规则分享码'),
        size: AckwrapDialogSize.large,
        closable: !_importing,
        focusClose: true,
        reserveScrollbarSpace: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Text(
              '导入会按名称合并规则：同名规则更新，缺失规则新增，其他现有规则保留。分享码不包含节点、策略组或规则订阅。'
              '导入也会更新最终策略，仅保存为草稿，不重载配置。',
              style: text.bodySmall?.copyWith(
                color: t.secondary,
                height: 5 / 3,
              ),
            ),
            AckwrapField(
              label: 'Base64 规则分享码',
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
                  decoration: const InputDecoration(
                    hintText: '粘贴 Base64 规则分享码',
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
            label: _needsReadback ? '关闭' : '取消',
            onPressed: _importing ? null : () => Navigator.of(context).pop(),
          ),
          AckwrapActionButton(
            key: const ValueKey('routing-import-submit'),
            label: _importing ? '导入中…' : '导入并合并',
            icon: Icons.file_upload_outlined,
            variant: AckwrapButtonVariant.successAction,
            onPressed: _canSubmit ? _submit : null,
          ),
        ],
      ),
    );
  }
}
