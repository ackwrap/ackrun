part of 'settings_page.dart';

const _mcpTokenPlaceholder = '<MCP_TOKEN>';

String _formatMcpConfig(
  String address,
  String token, {
  required McpService service,
  McpClientFormat format = McpClientFormat.generic,
}) => formatMcpClientSnippet(
  format: format,
  clientName: service.clientName,
  address: address,
  token: token,
);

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

class _McpPolicyControls extends StatelessWidget {
  const _McpPolicyControls({
    required this.accessMode,
    required this.toolProfile,
    required this.enabled,
    required this.onAccessChanged,
    required this.onProfileChanged,
  });

  final McpAccessMode accessMode;
  final McpToolProfile toolProfile;
  final bool enabled;
  final ValueChanged<McpAccessMode> onAccessChanged;
  final ValueChanged<McpToolProfile> onProfileChanged;

  String _accessLabel(McpAccessMode mode) => switch (mode) {
    McpAccessMode.readOnly => strings.mcpAccessReadOnly,
    McpAccessMode.control => strings.mcpAccessControl,
    McpAccessMode.full => strings.mcpAccessFull,
  };

  String _accessHint(McpAccessMode mode) => switch (mode) {
    McpAccessMode.readOnly => strings.mcpAccessReadOnlyHint,
    McpAccessMode.control => strings.mcpAccessControlHint,
    McpAccessMode.full => strings.mcpAccessFullHint,
  };

  String _profileLabel(McpToolProfile profile) => switch (profile) {
    McpToolProfile.compact => strings.mcpProfileCompact,
    McpToolProfile.full => strings.mcpProfileFull,
  };

  String _profileHint(McpToolProfile profile) => switch (profile) {
    McpToolProfile.compact => strings.mcpProfileCompactHint,
    McpToolProfile.full => strings.mcpProfileFullHint,
  };

  @override
  Widget build(BuildContext context) {
    final caption = _settingCaption(context);
    final labelStyle = _settingLabel(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Text(strings.mcpAccessModeLabel, style: labelStyle),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final mode in McpAccessMode.values)
                  AckwrapActionButton(
                    key: ValueKey('mcp-access-${mode.wire}'),
                    label: _accessLabel(mode),
                    size: AckwrapButtonSize.toolbar,
                    variant: accessMode == mode
                        ? AckwrapButtonVariant.primary
                        : AckwrapButtonVariant.secondary,
                    onPressed: enabled ? () => onAccessChanged(mode) : null,
                  ),
              ],
            ),
            Text(_accessHint(accessMode), style: caption),
          ],
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Text(strings.mcpToolProfileLabel, style: labelStyle),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final profile in McpToolProfile.values)
                  AckwrapActionButton(
                    key: ValueKey('mcp-profile-${profile.wire}'),
                    label: _profileLabel(profile),
                    size: AckwrapButtonSize.toolbar,
                    variant: toolProfile == profile
                        ? AckwrapButtonVariant.primary
                        : AckwrapButtonVariant.secondary,
                    onPressed: enabled
                        ? () => onProfileChanged(profile)
                        : null,
                  ),
              ],
            ),
            Text(_profileHint(toolProfile), style: caption),
          ],
        ),
      ],
    );
  }
}

class _McpPreview extends StatefulWidget {
  const _McpPreview({
    required this.value,
    required this.format,
    required this.onFormatChanged,
    required this.localStatus,
    required this.serviceEnabled,
    required this.hasIssuedToken,
    required this.writingLocal,
    required this.canEdit,
    required this.onInstallLocal,
    required this.onUninstallLocal,
    required this.showPrompts,
    required this.onCopyPrompt,
  });

  final String value;
  final McpClientFormat format;
  final ValueChanged<McpClientFormat> onFormatChanged;
  final McpLocalClientStatus? localStatus;
  final bool serviceEnabled;
  final bool hasIssuedToken;
  final bool writingLocal;
  final bool canEdit;
  final VoidCallback onInstallLocal;
  final VoidCallback onUninstallLocal;
  final bool showPrompts;
  final ValueChanged<String> onCopyPrompt;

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
        if (_expanded) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in McpClientFormat.values)
                AckwrapActionButton(
                  key: ValueKey('mcp-format-${item.id}'),
                  label: item == McpClientFormat.generic
                      ? strings.mcpFormatGeneric
                      : item.displayLabel,
                  size: AckwrapButtonSize.toolbar,
                  variant: widget.format == item
                      ? AckwrapButtonVariant.primary
                      : AckwrapButtonVariant.secondary,
                  onPressed: () => widget.onFormatChanged(item),
                ),
            ],
          ),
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
          if (widget.format.supportsLocalInstall) ...[
            if (widget.localStatus case final status?)
              Text(
                '${status.filePath} · ${status.entryConfigured
                    ? strings.mcpLocalStatusConfigured
                    : status.fileExists
                    ? strings.mcpLocalStatusNotConfigured
                    : strings.mcpLocalStatusFileMissing}',
                style: caption,
              ),
            if (!widget.hasIssuedToken)
              Text(strings.mcpInstallNeedIssuedToken, style: caption),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapActionButton(
                  key: const ValueKey('mcp-install-local'),
                  label: strings.mcpInstallToClient,
                  icon: Icons.download_done_rounded,
                  size: AckwrapButtonSize.toolbar,
                  variant: AckwrapButtonVariant.primary,
                  onPressed:
                      widget.canEdit &&
                          !widget.writingLocal &&
                          widget.serviceEnabled &&
                          widget.hasIssuedToken
                      ? widget.onInstallLocal
                      : null,
                ),
                if (widget.localStatus?.entryConfigured == true)
                  AckwrapActionButton(
                    key: const ValueKey('mcp-uninstall-local'),
                    label: strings.mcpRemoveFromClient,
                    icon: Icons.delete_outline_rounded,
                    size: AckwrapButtonSize.toolbar,
                    onPressed: widget.canEdit && !widget.writingLocal
                        ? widget.onUninstallLocal
                        : null,
                  ),
              ],
            ),
          ],
          if (widget.showPrompts) ...[
            Text(strings.mcpQuickPrompts, style: _settingLabel(context)),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapActionButton(
                  key: const ValueKey('mcp-prompt-diagnose'),
                  label: strings.mcpPromptDiagnoseLabel,
                  icon: Icons.copy_outlined,
                  size: AckwrapButtonSize.toolbar,
                  onPressed: widget.canEdit
                      ? () => widget.onCopyPrompt(strings.mcpPromptDiagnoseText)
                      : null,
                ),
                AckwrapActionButton(
                  key: const ValueKey('mcp-prompt-switch'),
                  label: strings.mcpPromptSwitchLabel,
                  icon: Icons.copy_outlined,
                  size: AckwrapButtonSize.toolbar,
                  onPressed: widget.canEdit
                      ? () => widget.onCopyPrompt(strings.mcpPromptSwitchText)
                      : null,
                ),
              ],
            ),
          ],
        ],
      ],
    );
  }
}
