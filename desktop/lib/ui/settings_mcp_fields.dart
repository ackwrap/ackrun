part of 'settings_page.dart';

const _mcpTokenPlaceholder = '<MCP_TOKEN>';

String _formatMcpConfig(
  String address,
  String token, {
  required McpService service,
}) => const JsonEncoder.withIndent('  ').convert({
  'mcpServers': {
    service.clientName: {
      'url': address,
      'headers': {'Authorization': 'Bearer $token'},
    },
  },
});

TextStyle _mcpCodeStyle(BuildContext context, Color color) => _settingCaption(
  context,
  color: color,
).copyWith(fontFamily: 'Consolas', fontFamilyFallback: const ['monospace']);

class _McpButton extends StatelessWidget {
  const _McpButton({
    super.key,
    required this.label,
    required this.minWidth,
    required this.onPressed,
    this.icon,
    this.variant = AckwrapButtonVariant.secondary,
  });

  final String label;
  final double minWidth;
  final VoidCallback? onPressed;
  final IconData? icon;
  final AckwrapButtonVariant variant;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      minWidth: MediaQuery.textScalerOf(context).scale(minWidth),
    ),
    child: AckwrapActionButton(
      label: label,
      size: AckwrapButtonSize.toolbar,
      variant: variant,
      icon: icon,
      onPressed: onPressed,
    ),
  );
}

class _McpFieldRow extends StatelessWidget {
  const _McpFieldRow({
    super.key,
    required this.label,
    required this.actionWidth,
    required this.field,
    required this.actions,
    this.error,
  });

  final String label;
  final double actionWidth;
  final Widget field;
  final List<Widget> actions;
  final String? error;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final inline =
          MediaQuery.sizeOf(context).width >= 640 &&
          constraints.maxWidth >=
              MediaQuery.textScalerOf(context).scale(120 + actionWidth);
      final input = AckwrapField(label: label, showLabel: false, child: field);
      final buttons = Wrap(spacing: 8, runSpacing: 8, children: actions);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          ExcludeSemantics(child: Text(label, style: _settingLabel(context))),
          Flex(
            direction: inline ? Axis.horizontal : Axis.vertical,
            spacing: 8,
            crossAxisAlignment: inline
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.stretch,
            children: [
              Flexible(flex: inline ? 1 : 0, fit: FlexFit.tight, child: input),
              buttons,
            ],
          ),
          if (error case final message?)
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                style: _settingCaption(
                  context,
                  color: AckwrapTokens.of(context).error,
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _McpPreview extends StatefulWidget {
  const _McpPreview({required this.value});

  final String value;

  @override
  State<_McpPreview> createState() => _McpPreviewState();
}

class _McpPreviewState extends State<_McpPreview> {
  final _scroll = ScrollController();
  var _expanded = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final caption = _settingCaption(context);
    final codeStyle = _mcpCodeStyle(context, t.secondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Semantics(
          expanded: _expanded,
          child: OutlinedButton(
            key: const ValueKey('mcp-details'),
            onPressed: () => setState(() => _expanded = !_expanded),
            style:
                ackwrapButtonStyle(
                  context,
                  variant: AckwrapButtonVariant.ghost,
                ).copyWith(
                  alignment: AlignmentDirectional.centerStart,
                  minimumSize: WidgetStatePropertyAll(
                    Size(0, t.controlHeight(16)),
                  ),
                  padding: const WidgetStatePropertyAll(EdgeInsets.zero),
                  backgroundColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
                  textStyle: WidgetStatePropertyAll(caption),
                ),
            child: Row(
              spacing: 2,
              children: [
                Icon(
                  _expanded ? Icons.arrow_drop_down : Icons.arrow_right,
                  size: 12,
                ),
                Flexible(child: Text(strings.clientConfiguration)),
              ],
            ),
          ),
        ),
        if (_expanded)
          LayoutBuilder(
            builder: (context, constraints) {
              const inset = 12.0;
              final measurement = TextPainter(
                text: TextSpan(text: widget.value, style: codeStyle),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              )..layout();
              final overflow =
                  measurement.width > constraints.maxWidth - 2 * inset;
              measurement.dispose();
              final code = SingleChildScrollView(
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.fromLTRB(
                  inset,
                  inset,
                  inset,
                  overflow ? inset + 15 : inset,
                ),
                child: Text(
                  widget.value,
                  key: const ValueKey('mcp-preview'),
                  style: codeStyle,
                  softWrap: false,
                ),
              );
              return ClipRRect(
                key: const ValueKey('mcp-preview-box'),
                borderRadius: BorderRadius.circular(t.radiusMedium),
                child: ColoredBox(
                  color: t.elevated,
                  child: AckwrapScrollbar(
                    axis: Axis.horizontal,
                    controller: _scroll,
                    thumbColor: t.pageScrollThumb,
                    child: code,
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}
