import 'dart:async';
import 'dart:io';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/material.dart';

import '../../ai_workbench/ai_profile_manager.dart';
import '../../ai_workbench/ai_usage_ledger.dart';
import '../../l10n/desktop_language.dart';
import '../advanced_tool_widgets.dart';
import '../source_widgets.dart' show SourceDialogScope;

part 'ai_workbench_profiles.dart';

enum _AiWorkbenchTab { usage, profiles }

class AiWorkbenchPage extends StatefulWidget {
  const AiWorkbenchPage({
    super.key,
    this.ledger,
    this.profileManager,
    this.refreshRevision = 0,
  });

  final AiUsageLedger? ledger;
  final AiProfileManager? profileManager;
  final int refreshRevision;

  @override
  State<AiWorkbenchPage> createState() => _AiWorkbenchPageState();
}

class _AiWorkbenchPageState extends State<AiWorkbenchPage> {
  late final AiUsageLedger _ledger = widget.ledger ?? AiUsageLedger();
  late final AiProfileManager _profiles =
      widget.profileManager ?? AiProfileManager();
  final _dialogs = SourceDialogScope();

  _AiWorkbenchTab _tab = _AiWorkbenchTab.usage;
  AiUsageWindow _window = AiUsageWindow.days7;
  AiUsageSnapshot? _snapshot;
  bool _loadingUsage = false;

  List<AiApiProfile> _savedProfiles = const [];
  Map<AiProfileTargetCli, String> _activeProfileIds = const {};
  List<AiCliInspection> _cliInspections = const [];
  final Map<String, AiProfileValidationResult> _validations = {};
  final Set<String> _validatingIds = {};
  bool _loadingProfiles = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reloadAll());
  }

  @override
  void didUpdateWidget(AiWorkbenchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshRevision != widget.refreshRevision) {
      unawaited(_reloadAll());
    }
  }

  @override
  void dispose() {
    _dialogs.dispose();
    super.dispose();
  }

  Future<void> _reloadAll() async {
    await Future.wait([_reloadUsage(), _reloadProfiles()]);
  }

  Future<void> _reloadUsage() async {
    if (_loadingUsage) return;
    setState(() => _loadingUsage = true);
    final window = _window;
    try {
      final snap = await _ledger.summarize(window: window);
      if (!mounted) return;
      setState(() => _snapshot = snap);
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _loadingUsage = false);
    }
  }

  Future<void> _reloadProfiles() async {
    if (_loadingProfiles) return;
    setState(() => _loadingProfiles = true);
    try {
      final workspace = await _profiles.loadWorkspace();
      final inspections = await _profiles.inspectLocalClis(
        activeIds: workspace.activeIds,
      );
      if (!mounted) return;
      setState(() {
        _savedProfiles = workspace.profiles;
        _activeProfileIds = workspace.activeIds;
        _cliInspections = inspections;
      });
    } catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _loadingProfiles = false);
    }
  }

  void _showError(Object error) {
    if (!mounted) return;
    AckwrapToastHost.show(
      context,
      _aiWorkbenchErrorMessage(error),
      kind: AckwrapToastKind.error,
    );
  }

  void _selectWindow(AiUsageWindow next) {
    if (_window == next) return;
    setState(() => _window = next);
    unawaited(_reloadUsage());
  }

  void _updateState(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  @override
  Widget build(BuildContext context) {
    return AdvancedToolScroll(
      children: [
        _buildToolbar(context),
        if (_tab == _AiWorkbenchTab.usage)
          ..._buildUsageSections(context)
        else
          ..._buildProfileSections(context),
      ],
    );
  }

  Widget _buildToolbar(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AckwrapActionButton(
                  key: const ValueKey('ai-tab-usage'),
                  label: strings.aiTabUsage,
                  icon: Icons.analytics_outlined,
                  size: AckwrapButtonSize.toolbar,
                  variant: _tab == _AiWorkbenchTab.usage
                      ? AckwrapButtonVariant.primary
                      : AckwrapButtonVariant.secondary,
                  onPressed: () => setState(() => _tab = _AiWorkbenchTab.usage),
                ),
                AckwrapActionButton(
                  key: const ValueKey('ai-tab-profiles'),
                  label: strings.aiTabProfiles,
                  icon: Icons.switch_account_outlined,
                  size: AckwrapButtonSize.toolbar,
                  variant: _tab == _AiWorkbenchTab.profiles
                      ? AckwrapButtonVariant.primary
                      : AckwrapButtonVariant.secondary,
                  onPressed: () =>
                      setState(() => _tab = _AiWorkbenchTab.profiles),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_tab == _AiWorkbenchTab.usage)
                  for (final (w, label) in [
                    (AiUsageWindow.today, strings.aiWindowToday),
                    (AiUsageWindow.days7, strings.aiWindow7Days),
                    (AiUsageWindow.days30, strings.aiWindow30Days),
                  ])
                    AckwrapActionButton(
                      key: ValueKey('ai-window-${w.days}'),
                      label: label,
                      size: AckwrapButtonSize.toolbar,
                      variant: _window == w
                          ? AckwrapButtonVariant.primary
                          : AckwrapButtonVariant.secondary,
                      onPressed: _loadingUsage ? null : () => _selectWindow(w),
                    ),
                AckwrapActionButton(
                  key: const ValueKey('ai-refresh'),
                  label: strings.aiRefreshScan,
                  icon: Icons.refresh_rounded,
                  size: AckwrapButtonSize.toolbar,
                  onPressed: _loadingUsage || _loadingProfiles
                      ? null
                      : _reloadAll,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildUsageSections(BuildContext context) {
    final snap = _snapshot;
    final totals = snap?.totals;
    return [
      AckwrapNotice(message: strings.aiPrivacyNotice),
      if (totals != null) _buildKpiGrid(context, snap!, totals),
      AdvancedToolSection(
        title: strings.aiContextAlertsTitle,
        description: strings.aiContextAlertsDesc,
        actions: const [],
        child: snap == null
            ? Text(
                strings.readingConfiguration,
                style: Theme.of(context).textTheme.bodySmall,
              )
            : snap.highContextSessions.isEmpty
            ? Text(
                strings.aiContextAlertsHealthy,
                style: Theme.of(context).textTheme.bodySmall,
              )
            : Column(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final alert in snap.highContextSessions)
                    _buildContextAlertTile(context, alert),
                ],
              ),
      ),
      AdvancedToolSection(
        title: strings.aiByClientTitle,
        description: strings.aiByClientDesc,
        actions: const [],
        child: snap == null
            ? Text(
                strings.readingConfiguration,
                style: Theme.of(context).textTheme.bodySmall,
              )
            : snap.byClient.isEmpty
            ? Text(
                strings.aiNoUsageFound,
                style: Theme.of(context).textTheme.bodySmall,
              )
            : Column(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final row in snap.byClient)
                    _buildAggregateTile(context, row),
                ],
              ),
      ),
      if (snap != null && snap.byModel.isNotEmpty)
        AdvancedToolSection(
          title: strings.aiByModelTitle,
          description: strings.aiByModelDesc,
          actions: const [],
          child: Column(
            spacing: 8,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final row in snap.byModel)
                _buildAggregateTile(context, row),
            ],
          ),
        ),
    ];
  }

  Widget _buildKpiGrid(
    BuildContext context,
    AiUsageSnapshot snap,
    AiUsageAggregate totals,
  ) {
    final hitPct = (totals.cacheHitRatio * 100).toStringAsFixed(1);
    final items = [
      (
        title: strings.aiMetricTurns,
        value: '${totals.turns}',
        subtitle: strings.aiMetricScannedFiles(snap.scannedFiles),
      ),
      (
        title: strings.aiMetricTotalTokens,
        value: _formatTokens(totals.totalTokens),
        subtitle: strings.aiMetricInputOutput(
          _formatTokens(totals.totalInputTokens),
          _formatTokens(totals.outputTokens),
        ),
      ),
      (
        title: strings.aiMetricCacheHit,
        value: '$hitPct%',
        subtitle: strings.aiMetricCacheRead(
          _formatTokens(totals.cacheReadTokens),
        ),
      ),
      (
        title: strings.aiMetricOfficialCost,
        value: _formatUsd(totals.officialCostUsd),
        subtitle: strings.aiMetricOfficialCostHint,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 880
            ? 4
            : constraints.maxWidth >= 480
            ? 2
            : 1;
        final spacing = 12.0;
        final cardWidth =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        final t = AckwrapTokens.of(context);
        final theme = Theme.of(context);
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final item in items)
              SizedBox(
                width: cardWidth,
                child: Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          item.title,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: t.secondary,
                          ),
                        ),
                        Text(
                          item.value,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          item.subtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: t.tertiary,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildContextAlertTile(
    BuildContext context,
    AiSessionContextAlert alert,
  ) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final critical = alert.level == AiContextAlertLevel.critical;
    final shortId = alert.sessionId.length > 14
        ? '${alert.sessionId.substring(0, 14)}…'
        : alert.sessionId;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(t.radiusMedium),
        border: Border.all(color: critical ? t.error : t.warning),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  '${alert.client.displayName} · ${alert.primaryModel} ($shortId)',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  strings.aiContextPeakLabel(
                    _formatTokens(alert.peakContextTokens),
                    alert.turns,
                    _formatUsd(alert.officialCostUsd),
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.secondary,
                  ),
                ),
              ],
            ),
            AckwrapStatusPill(
              label: critical
                  ? strings.aiContextCritical
                  : strings.aiContextWarning,
              isError: critical,
              highlight: !critical,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAggregateTile(BuildContext context, AiUsageAggregate row) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context);
    final hitPct = (row.cacheHitRatio * 100).toStringAsFixed(1);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.inset,
        borderRadius: BorderRadius.circular(t.radiusMedium),
        border: Border.all(color: t.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  row.label,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  strings.aiUsageRowSummary(
                    row.turns,
                    _formatTokens(row.uncachedInputTokens),
                    _formatTokens(row.cacheReadTokens),
                    _formatTokens(row.outputTokens),
                    hitPct,
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: t.secondary,
                  ),
                ),
              ],
            ),
            Text(
              _formatUsd(row.officialCostUsd),
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _formatTokens(int value) {
  if (value >= 1000000) {
    return '${(value / 1000000).toStringAsFixed(2)}M';
  }
  if (value >= 1000) {
    return '${(value / 1000).toStringAsFixed(1)}K';
  }
  return '$value';
}

String _formatUsd(double usd) => 'US\$${usd.toStringAsFixed(2)}';

String _aiWorkbenchErrorMessage(Object error) => switch (error) {
  AiProfileRestoreConflict() => strings.aiCliBaselineConflict,
  FormatException(:final message) when message.trim().isNotEmpty =>
    '${strings.checkFailed}: ${message.trim()}',
  FormatException() => strings.aiProfileInvalidInput,
  FileSystemException(:final message, :final osError) => () {
    final parts = <String>[
      if (message.trim().isNotEmpty) message.trim(),
      if (osError?.message.trim() case final m? when m.isNotEmpty) m,
    ];
    return parts.isEmpty
        ? strings.mcpLocalWriteFailed
        : '${strings.mcpLocalWriteFailed} (${parts.join(': ')})';
  }(),
  _ => advancedToolError(error),
};
