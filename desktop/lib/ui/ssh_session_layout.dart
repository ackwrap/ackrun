part of 'ssh_hosts_page.dart';

class _SshSessionHeader extends StatelessWidget {
  const _SshSessionHeader({
    required this.name,
    required this.workbench,
    required this.message,
    required this.state,
    required this.onReconnect,
    required this.onClose,
  });

  final String name, message;
  final bool workbench;
  final _SshTerminalState state;
  final VoidCallback? onReconnect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tokens = AckwrapTokens.of(context);
    final theme = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(bottom: BorderSide(color: tokens.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        child: Row(
          spacing: 12,
          children: [
            Icon(Icons.terminal_rounded, color: tokens.accent, size: 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: theme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    workbench ? 'SSH 工作台 · 独立会话' : '快速 Shell',
                    style: theme.bodySmall,
                  ),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      message,
                      style: theme.bodySmall?.copyWith(
                        color: switch (state) {
                          _SshTerminalState.failed => tokens.error,
                          _SshTerminalState.connected => tokens.success,
                          _ => tokens.secondary,
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            AckwrapIconAction(
              label: '重连',
              icon: Icons.refresh_rounded,
              size: AckwrapButtonSize.toolbar,
              onPressed: onReconnect,
            ),
            AckwrapIconAction(
              label: workbench ? '关闭工作台' : '关闭 Shell',
              icon: Icons.close_rounded,
              size: AckwrapButtonSize.toolbar,
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

class _SshSessionLayout extends StatefulWidget {
  const _SshSessionLayout({
    super.key,
    required this.workbench,
    required this.files,
    required this.active,
    required this.terminal,
  });

  final bool workbench;
  final SshSftpApi? files;
  final bool Function() active;
  final Widget terminal;

  @override
  State<_SshSessionLayout> createState() => _SshSessionLayoutState();
}

class _SshSessionLayoutState extends State<_SshSessionLayout> {
  double _fraction = .29;
  bool _showFiles = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.workbench) return widget.terminal;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final wide = width >= 820;
        final filesWidth = wide
            ? (width * _fraction).clamp(310.0, width * .58)
            : width;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!wide)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: false,
                      label: Text('终端'),
                      icon: Icon(Icons.terminal_rounded),
                    ),
                    ButtonSegment(
                      value: true,
                      label: Text('SFTP 文件'),
                      icon: Icon(Icons.folder_outlined),
                    ),
                  ],
                  selected: {_showFiles},
                  onSelectionChanged: (selection) =>
                      setState(() => _showFiles = selection.single),
                ),
              ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    left: wide ? filesWidth + 5 : 0,
                    child: Visibility(
                      visible: wide || !_showFiles,
                      maintainState: true,
                      maintainAnimation: true,
                      maintainSize: true,
                      child: widget.terminal,
                    ),
                  ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: 0,
                    width: filesWidth,
                    child: Visibility(
                      visible: wide || _showFiles,
                      maintainState: true,
                      maintainAnimation: true,
                      maintainSize: true,
                      child: switch (widget.files) {
                        final files? => SshSftpPane(
                          key: ObjectKey(files),
                          api: files,
                          active: () =>
                              widget.active() && identical(widget.files, files),
                        ),
                        null => const AckwrapEmptyState(
                          message: '终端连接后可浏览 SFTP 文件。',
                          icon: Icons.folder_outlined,
                        ),
                      },
                    ),
                  ),
                  if (wide)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: filesWidth,
                      width: 5,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeColumn,
                        child: GestureDetector(
                          onHorizontalDragUpdate: (detail) => setState(() {
                            _fraction = ((filesWidth + detail.delta.dx) / width)
                                .clamp(310.0 / width, .58);
                          }),
                          child: ColoredBox(
                            color: AckwrapTokens.of(context).line,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
