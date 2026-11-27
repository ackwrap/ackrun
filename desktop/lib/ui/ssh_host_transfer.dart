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
            ? (password == _confirm.text ? null : '两次输入的分享密码不一致。')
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
            ? '无法确认导入结果。请关闭弹窗并核对列表，再决定是否重新导入。'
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
      if (_active) setState(() => _error = '无法写入剪贴板，请重试复制。');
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
        title: Text(_sharing ? '加密分享 SSH 主机' : '导入 SSH 主机'),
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
                    : '已选 ${hosts.length} 台主机：'
                          '${hosts.take(3).map((host) => host.name).join('、')}'
                          '${hosts.length > 3 ? '等' : ''}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            const Text('分享码包含主机和关联凭据，并由分享密码加密。节点入口和指纹信任不会随分享迁移，导入后请核对连接路径及指纹。'),
            if (issued)
              Text(_copied ? '加密分享码已复制。' : '分享码已生成，可以复制。')
            else ...[
              if (!_sharing)
                AckwrapField(
                  label: 'SSH 主机分享码',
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
                    decoration: const InputDecoration(
                      hintText: '粘贴以 ackwrap-ssh-v1. 开头的分享码',
                    ),
                  ),
                ),
              advancedTextField(
                '分享密码',
                _password,
                enabled: editable,
                secret: true,
                hint: '至少 8 个字符',
              ),
              if (_sharing)
                advancedTextField(
                  '确认分享密码',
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
            label: '关闭',
            onPressed: _busy ? null : () => Navigator.pop(context),
          ),
          AckwrapActionButton(
            label: _busy
                ? '处理中…'
                : issued
                ? '复制分享码'
                : _sharing
                ? '生成分享码'
                : '解密并导入',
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
