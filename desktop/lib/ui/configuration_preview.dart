part of 'configuration_page.dart';

// Module colors are the deployed WebUI's 5% washes, 50% borders and badges.
enum _PreviewModule {
  log(ConfigModule.log, 'log', 0x2b7fff, 0x51a2ff, 0x8ec5ff),
  inbounds(ConfigModule.inbounds, 'inbounds', 0x00b8db, 0x00d3f2, 0x53eafd),
  outbounds(ConfigModule.outbounds, 'outbounds', 0x00bc7d, 0x00d492, 0x5ee9b5),
  endpoints(ConfigModule.endpoints, 'endpoints', 0x00bba7, 0x00d5be, 0x46ecd5),
  routingRules(
    ConfigModule.routingRules,
    'route.rules',
    0xfe9a00,
    0xffb900,
    0xffd230,
  ),
  ruleSets(
    ConfigModule.ruleSets,
    'route.rule_set',
    0xff6900,
    0xff8904,
    0xffb86a,
  ),
  dns(ConfigModule.dnsServers, 'dns', 0x8e51ff, 0xa684ff, 0xc4b4ff),
  ntp(ConfigModule.ntp, 'ntp', 0xf6339a, 0xfb64b6, 0xfda5d5),
  experimental(
    ConfigModule.experimental,
    'experimental',
    0x62748e,
    0x90a1b9,
    0xcad5e2,
  );

  const _PreviewModule(
    this.module,
    this.jsonKey,
    this.wash,
    this.line,
    this.badge,
  );

  final ConfigModule module;
  final String jsonKey;
  final int wash, line, badge;

  int count(ConfigGenerationPreview preview) => preview.counts[module] ?? 0;

  String detail(ConfigGenerationPreview preview) => switch (this) {
    log when preview.logLevel != null => 'level=${preview.logLevel}',
    dns when count(preview) > 0 => strings.dnsRules(
      (preview.counts[ConfigModule.dnsRules] ?? 0).toString(),
    ),
    ntp => switch (data(preview)) {
      {'server': final String server} when server.isNotEmpty => server,
      _ => description,
    },
    _ => description,
  };

  Object? data(ConfigGenerationPreview preview) =>
      this == dns ? preview.config['dns'] : preview.moduleData(module);

  String get label => switch (this) {
    log => strings.logs,
    inbounds => strings.inbound,
    outbounds => strings.outboundsAndProxyGroups,
    endpoints => strings.end,
    routingRules => strings.routes,
    ruleSets => strings.ruleSets,
    dns => 'DNS',
    ntp => 'NTP',
    experimental => strings.experimentalFunctions,
  };

  String get description => switch (this) {
    log => strings.ungenerated,
    inbounds => strings.fromRunningModeAndLocalListening,
    outbounds => strings.fromNodesNodesAndProxyGroups,
    endpoints => strings.wireguardEtAlEndpointTypeNode,
    routingRules => strings.fromRulesManagementAndProxyGroup,
    ruleSets => strings.automaticallyGeneratedFromGeoRulesSubscription,
    dns => strings.notEnabled,
    ntp => strings.notEnabled,
    experimental => '${strings.proxyMode} / ${strings.cacheFile}',
  };
}

const _prettyJson = JsonEncoder.withIndent('  ');
typedef _CopyConfigPreview = Future<void> Function(String);

class _ConfigPreviewPanel extends StatefulWidget {
  const _ConfigPreviewPanel({
    super.key,
    required this.preview,
    required this.failure,
    required this.generating,
    required this.onPreview,
    required this.onCopy,
  });

  final ConfigGenerationPreview? preview;
  final ({String message, bool invalid})? failure;
  final bool generating;
  final VoidCallback? onPreview;
  final _CopyConfigPreview onCopy;

  @override
  State<_ConfigPreviewPanel> createState() => _ConfigPreviewPanelState();
}

class _ConfigPreviewPanelState extends State<_ConfigPreviewPanel> {
  final _previewFocus = FocusNode();
  final _expandedRows = <int>{};

  @override
  void dispose() {
    _previewFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final preview = widget.preview;
    final failure = widget.failure;
    return _ConfigSurface(
      key: const ValueKey('config-module-section'),
      padding: 0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: mobile
                ? const EdgeInsets.all(12)
                : const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: _header(context, preview != null, failure?.invalid == true),
          ),
          Divider(height: 1, color: t.glass ? t.border : t.text),
          Padding(
            padding: EdgeInsets.all(mobile ? 12 : 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                if (failure case final item?)
                  AckwrapNotice(message: item.message, isError: true),
                if (preview != null)
                  _moduleGrid(preview)
                else
                  SizedBox(
                    height: mobile ? 96 : 256,
                    child: Center(
                      child: Text(
                        widget.generating
                            ? strings.generating
                            : strings.noConfigurationPreviewAvailable,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, bool valid, bool invalid) {
    final t = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Semantics(
          header: true,
          child: Text(
            strings.modularConfigurationPreview,
            style: text.titleSmall,
          ),
        ),
        _ConfigCaption(strings.eachBlockCorrespondsToTopField),
      ],
    );
    if (!valid && !invalid) return heading;
    final color = valid
        ? t.dark
              ? const Color(0xff5ee9b5)
              : const Color(0xff047857)
        : t.error;
    final status = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        Icon(
          valid ? Icons.check_circle_outline : Icons.cancel_outlined,
          size: 14,
          color: color,
        ),
        Text(
          valid ? strings.verifyed : strings.validationFailed,
          style: text.bodyMedium?.copyWith(color: color, letterSpacing: 0),
        ),
      ],
    );
    if (!valid) {
      return Row(
        spacing: 8,
        children: [
          Expanded(child: heading),
          status,
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = MediaQuery.sizeOf(context).width < 640;
        final scaled = MediaQuery.textScalerOf(context).scale(1);
        final actionWidth = compact
            ? (constraints.maxWidth * .188).clamp(85.0, 104.0)
            : 130.0;
        final action = SizedBox(
          width: actionWidth * scaled,
          child: OutlinedButton(
            key: const ValueKey('config-preview-open'),
            focusNode: _previewFocus,
            style: ackwrapButtonStyle(context).copyWith(
              minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(22))),
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 12),
              ),
              textStyle: WidgetStatePropertyAll(
                text.bodySmall?.copyWith(letterSpacing: 0),
              ),
              side: WidgetStateProperty.resolveWith(
                (states) => BorderSide(
                  color: states.contains(WidgetState.focused)
                      ? t.accent
                      : t.border,
                ),
              ),
              backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
              ),
            ),
            onPressed: widget.onPreview == null
                ? null
                : () {
                    _previewFocus.requestFocus();
                    widget.onPreview!();
                  },
            child: Text(
              strings.previewFinalProfile,
              textAlign: TextAlign.center,
            ),
          ),
        );
        final actions = Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [status, action],
        );
        if (constraints.maxWidth < 360 * scaled) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [heading, actions],
          );
        }
        return Row(
          spacing: 8,
          children: [
            Expanded(child: heading),
            actions,
          ],
        );
      },
    );
  }

  Widget _moduleGrid(ConfigGenerationPreview preview) => LayoutBuilder(
    builder: (context, constraints) {
      const modules = _PreviewModule.values;
      final wide =
          MediaQuery.sizeOf(context).width >= 1280 &&
          constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(640);
      Widget card(int index) {
        final module = modules[index];
        final row = index ~/ 2;
        return _ConfigModuleCard(
          key: ValueKey('config-module-${module.jsonKey}'),
          module: module,
          preview: preview,
          paired: wide,
          expanded: _expandedRows.contains(row),
          onToggle: () => setState(() {
            if (!_expandedRows.remove(row)) _expandedRows.add(row);
          }),
          onCopy: widget.onCopy,
        );
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          if (wide)
            for (var i = 0; i < modules.length; i += 2)
              IntrinsicHeight(
                child: Row(
                  spacing: 16,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: card(i)),
                    Expanded(
                      child: i + 1 < modules.length
                          ? card(i + 1)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              )
          else
            for (var i = 0; i < modules.length; i++) card(i),
        ],
      );
    },
  );
}

class _ConfigModuleCard extends StatelessWidget {
  const _ConfigModuleCard({
    super.key,
    required this.module,
    required this.preview,
    required this.paired,
    required this.expanded,
    required this.onToggle,
    required this.onCopy,
  });

  final _PreviewModule module;
  final ConfigGenerationPreview preview;
  final bool paired, expanded;
  final VoidCallback onToggle;
  final _CopyConfigPreview onCopy;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final text = Theme.of(context).textTheme;
    final fill = Color(0xff000000 | module.wash);
    final line = Color(0xff000000 | module.line);
    final badgeColor = t.dark
        ? Color(0xff000000 | module.badge)
        : HSLColor.fromColor(fill).withLightness(.29).toColor();
    final count = '${module.count(preview)}';
    final badgeStyle = text.bodySmall?.copyWith(
      color: badgeColor,
      letterSpacing: 0,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final scaler = MediaQuery.textScalerOf(context);
    final badgeWidth =
        (12 +
                TextPainter.computeWidth(
                  text: TextSpan(text: count, style: badgeStyle),
                  textDirection: Directionality.of(context),
                  textScaler: scaler,
                ))
            .ceilToDouble()
            .clamp(24.0, double.infinity);
    final code = expanded
        ? _prettyJson.convert({module.jsonKey: module.data(preview)})
        : null;
    final copyWidth = scaler.scale(48);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(t.radiusDialog),
        color: fill.withValues(alpha: .05),
        border: Border.all(color: line.withValues(alpha: .5)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Stack(
            children: [
              _ConfigDisclosure(
                buttonKey: ValueKey('config-module-toggle-${module.jsonKey}'),
                expanded: expanded,
                onPressed: onToggle,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 4,
                        children: [
                          Text(
                            module.label,
                            style: text.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0,
                            ),
                          ),
                          _ConfigCaption(module.detail(preview), small: true),
                        ],
                      ),
                    ),
                    if (expanded)
                      SizedBox(width: copyWidth, height: t.controlHeight(32)),
                    DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: const StadiumBorder(),
                        color: fill.withValues(alpha: .10),
                      ),
                      child: Container(
                        constraints: BoxConstraints(
                          minWidth: badgeWidth,
                          minHeight: 24,
                        ),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(
                          count,
                          semanticsLabel: strings.items(count.toString()),
                          style: badgeStyle,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                      ),
                    ),
                  ],
                ),
              ),
              if (code != null)
                PositionedDirectional(
                  end: badgeWidth + 32, // Chevron (16) and two gaps (8 each).
                  top: 0,
                  width: copyWidth,
                  child: AckwrapActionButton(
                    key: ValueKey('config-module-copy-${module.jsonKey}'),
                    label: strings.copy,
                    size: AckwrapButtonSize.table,
                    onPressed: () => onCopy(code),
                  ),
                ),
            ],
          ),
          if (code != null)
            _ConfigCodePreview(
              key: ValueKey('config-module-code-${module.jsonKey}'),
              code: code,
              minHeight: paired ? 234 : 154,
              maxHeight: 320,
            ),
        ],
      ),
    );
  }
}

class _ConfigDisclosure extends StatelessWidget {
  const _ConfigDisclosure({
    required this.buttonKey,
    required this.expanded,
    required this.onPressed,
    required this.child,
  });

  final Key buttonKey;
  final bool expanded;
  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Semantics(
      expanded: expanded,
      child: TextButton(
        key: buttonKey,
        onPressed: onPressed,
        style: ackwrapButtonStyle(context, variant: AckwrapButtonVariant.ghost)
            .copyWith(
              padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              foregroundColor: WidgetStatePropertyAll(t.text),
              shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
              minimumSize: WidgetStatePropertyAll(Size(0, t.controlHeight(39))),
            ),
        child: child,
      ),
    );
  }
}

class _FinalConfigPreviewDialog extends StatelessWidget {
  const _FinalConfigPreviewDialog({
    required this.preview,
    required this.onCopy,
  });

  final ConfigGenerationPreview preview;
  final _CopyConfigPreview onCopy;

  @override
  Widget build(BuildContext context) {
    final code = _prettyJson.convert(preview.config);
    return AckwrapDialog(
      panelKey: const ValueKey('config-preview-panel'),
      title: Text(strings.finalProfileDeSensitizationPreview),
      width: 1152,
      focusClose: true,
      headerActions: [
        AckwrapActionButton(
          label: strings.copyPreview,
          onPressed: () => onCopy(code),
        ),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          _ConfigCaption(strings.thisReadOnlyDetailsOfVerified),
          SizedBox(
            height: MediaQuery.sizeOf(context).height * .68,
            child: _ConfigCodePreview(code: code),
          ),
        ],
      ),
    );
  }
}

class _ConfigCodePreview extends StatelessWidget {
  const _ConfigCodePreview({
    super.key,
    required this.code,
    this.minHeight = 0,
    this.maxHeight = double.infinity,
  });

  final String code;
  final double minHeight, maxHeight;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Container(
      constraints: BoxConstraints(minHeight: minHeight, maxHeight: maxHeight),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(t.radiusLarge),
        color: Colors.black.withValues(alpha: t.dark ? .30 : .06),
        border: Border.all(color: t.cardBorder),
      ),
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(16),
        child: Text(
          code,
          style: TextStyle(
            fontFamily: Theme.of(context).platform == TargetPlatform.windows
                ? 'Consolas'
                : 'monospace',
            fontSize: 12,
            height: 5 / 3,
            letterSpacing: 0,
            color: t.text,
          ),
        ),
      ),
    );
  }
}
