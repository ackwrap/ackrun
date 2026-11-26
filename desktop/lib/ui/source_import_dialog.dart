import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../management_api.dart';
import 'source_widgets.dart';

enum _Work { paste, preview, import }

class SourceImportDialog extends StatefulWidget {
  const SourceImportDialog({
    super.key,
    required this.api,
    required this.canUse,
  });

  final LibraryApi api;
  final bool Function() canUse;

  @override
  State<SourceImportDialog> createState() => _SourceImportDialogState();
}

class _SourceImportDialogState extends State<SourceImportDialog> {
  String? _content;
  NodeImportPreview? _preview;
  String? _error;
  _Work? _work;

  bool get _current =>
      mounted && widget.canUse() && ModalRoute.of(context)?.isActive == true;

  Future<void> _run<T>(
    _Work work,
    Future<T> Function() request,
    void Function(T) finish,
    String failure,
  ) async {
    if (!_current || _work != null) return;
    setState(() {
      _work = work;
      _error = null;
    });
    try {
      final result = await request();
      if (!_current) return;
      setState(() => _work = null);
      finish(result);
    } catch (_) {
      if (!_current) return;
      setState(() {
        _work = null;
        _error = failure;
      });
    }
  }

  void _paste() {
    if (!_current || _work != null) return;
    setState(() {
      _content = null;
      _preview = null;
    });
    _run(_Work.paste, () => Clipboard.getData(Clipboard.kTextPlain), (data) {
      final content = data?.text?.trim() ?? '';
      setState(() {
        if (content.isEmpty) {
          _error = '剪贴板中没有可粘贴的文本。';
        } else {
          _content = content;
        }
      });
    }, '无法读取剪贴板。');
  }

  void _requestPreview() {
    final content = _content;
    if (content == null) return;
    _run(
      _Work.preview,
      () => widget.api.previewNodeImport(content),
      (preview) => setState(() => _preview = preview),
      '无法预览，请检查粘贴的内容。',
    );
  }

  void _confirm() {
    final content = _content;
    if (content == null || (_preview?.count ?? 0) == 0) return;
    _run(
      _Work.import,
      () => widget.api.importNodes(content),
      (count) => Navigator.of(context).pop(count),
      '无法确认导入结果，请检查节点列表后重试。',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = _preview;
    final previewNames = preview?.names.take(6).toList() ?? const <String>[];
    final busy = _work != null;
    final readyToImport = (preview?.count ?? 0) > 0;
    return PopScope(
      canPop: _work != _Work.import,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyV, control: true): _paste,
        },
        child: Focus(
          autofocus: true,
          child: AckwrapDialog(
            size: AckwrapDialogSize.wide,
            closable: _work != _Work.import,
            title: const Text('导入节点'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('复制节点分享链接或节点配置后粘贴。出于安全考虑，不显示原文。'),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: busy ? null : _paste,
                    icon: const Icon(Icons.content_paste, size: 17),
                    label: Text(_content == null ? '从剪贴板粘贴' : '重新粘贴'),
                  ),
                  if (_content != null) ...[
                    const SizedBox(height: 8),
                    const Text('已粘贴节点内容'),
                  ],
                  if (busy) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      minHeight: 2,
                      semanticsLabel: switch (_work!) {
                        _Work.paste => '正在读取剪贴板',
                        _Work.preview => '正在预览节点',
                        _Work.import => '正在导入节点',
                      },
                    ),
                  ],
                  if (_error case final error?) ...[
                    const SizedBox(height: 8),
                    AckwrapNotice(message: error, isError: true),
                  ],
                  if (preview != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      preview.count == 0
                          ? '未识别到可导入节点。'
                          : '可导入 ${preview.count} 个节点',
                      style: theme.textTheme.titleSmall,
                    ),
                    for (final name in previewNames)
                      Text(
                        sourceLabel(name, '未命名节点'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    if (preview.count > previewNames.length &&
                        previewNames.isNotEmpty)
                      Text('仅显示前 ${previewNames.length} 个名称。'),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    '仅提交到手动节点库；客户端不会发起保存配置、启动或重载核心。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton(
                onPressed: _work == _Work.import
                    ? null
                    : () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: busy || _content == null
                    ? null
                    : readyToImport
                    ? _confirm
                    : _requestPreview,
                child: Text(readyToImport ? '确认导入' : '预览节点'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
