import 'dart:async';
import 'dart:math';

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException, RealtimeEvent;
import '../library_node_actions.dart';
import '../node_inspections_api.dart';
import '../l10n/desktop_language.dart';

part 'source_node_trace.dart';

typedef ShareTarget = ({int id, String name});

class SourceNodeShares extends StatefulWidget {
  const SourceNodeShares({super.key, required this.targets, required this.api});

  final List<ShareTarget> targets;
  final NodeInspectionsApi api;

  @override
  State<SourceNodeShares> createState() => _SourceNodeSharesState();
}

class _SourceNodeSharesState extends State<SourceNodeShares> {
  final _links = <String>[];
  final _failures = <String>[];
  bool _loading = true;
  bool _copying = false;
  bool _copied = false;
  bool _copyFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _links.clear();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _copied = false;
      _copyFailed = false;
      _links.clear();
      _failures.clear();
    });
    for (var offset = 0; offset < widget.targets.length; offset += 5) {
      if (!mounted) return;
      final batch = widget.targets.skip(offset).take(5);
      final results = await Future.wait(
        batch.map((node) async {
          try {
            return (name: node.name, link: await widget.api.share(node.id));
          } catch (_) {
            return (name: node.name, link: null);
          }
        }),
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      setState(() {
        for (final result in results) {
          if (result.link case final link?) {
            _links.add(link);
          } else {
            _failures.add(result.name);
          }
        }
      });
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _copy() async {
    if (_copying || _loading || _links.isEmpty) return;
    setState(() {
      _copying = true;
      _copyFailed = false;
    });
    try {
      await Clipboard.setData(ClipboardData(text: _links.join('\n')));
      if (mounted) setState(() => _copied = true);
    } catch (_) {
      if (mounted) setState(() => _copyFailed = true);
    } finally {
      if (mounted) setState(() => _copying = false);
    }
  }

  @override
  Widget build(BuildContext context) => AckwrapDialog(
    panelKey: const ValueKey('node-share-dialog'),
    title: Text(strings.batchSharingNode(widget.targets.length.toString())),
    size: AckwrapDialogSize.large,
    focusClose: true,
    reserveScrollbarSpace: true,
    content: Column(
      spacing: 16,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _InspectionBox(
          warning: true,
          child: Text(strings.shareLinksContainNodeConnectionsPasswords),
        ),
        Semantics(
          liveRegion: true,
          child: Text(
            _loading
                ? strings.generatingSharedLinks(
                    (_links.length + _failures.length).toString(),
                    widget.targets.length.toString(),
                  )
                : strings.generatedSuccessfulFailed(
                    _links.length.toString(),
                    _failures.length.toString(),
                  ),
          ),
        ),
        if (_failures.isNotEmpty)
          _InspectionBox(
            error: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(strings.followingNodesSharingFailedAndSuccessful),
                for (final name in _failures) AckwrapFlagText(name),
              ],
            ),
          ),
        if (_links.isNotEmpty)
          _InspectionBox(
            child: Text(
              strings.shareLinksHiddenClickCopyTo(_links.length.toString()),
            ),
          ),
        if (_copyFailed)
          AckwrapNotice(
            message: strings.canNotWriteSystemClipboardTry,
            isError: true,
          ),
      ],
    ),
    actions: [
      _InspectionButton(
        strings.close,
        onPressed: () => Navigator.of(context).pop(),
      ),
      _InspectionButton(
        strings.regenerate,
        icon: Icons.refresh,
        onPressed: _loading || _copying ? null : _load,
      ),
      _InspectionButton(
        _copied
            ? strings.copyed
            : _failures.isEmpty
            ? strings.copyAllLinks
            : strings.copySuccessfulLinks(_links.length.toString()),
        icon: Icons.copy_outlined,
        onPressed: _loading || _copying || _links.isEmpty ? null : _copy,
      ),
    ],
  );
}

/// On a phone the diagnostic owns the available width. Keep the title and
/// controls reachable when a long result scrolls below them.
class _MobileInspection extends StatelessWidget {
  const _MobileInspection({
    required this.panelKey,
    required this.title,
    required this.child,
    this.action,
  });

  final Key panelKey;
  final String title;
  final Widget child;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Dialog.fullscreen(
      key: panelKey,
      backgroundColor: t.base,
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          namesRoute: true,
                          child: AckwrapFlagText(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                      ?action,
                      const SizedBox.square(
                        dimension: 44,
                        child: CloseButton(),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: t.line),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 20),
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SourceNodeExit extends StatefulWidget {
  const SourceNodeExit({
    super.key,
    required this.name,
    required this.uid,
    this.api,
  });
  final String name, uid;
  final NodeInspectionsApi? api;

  @override
  State<SourceNodeExit> createState() => _SourceNodeExitState();
}

class _SourceNodeExitState extends State<SourceNodeExit> {
  NodeExitResult? _result;
  String? _failure, _geoError, _provider;
  bool _running = false;
  bool _geo = false;
  bool _geoRunning = false;
  bool _loadingProviders = false;
  List<NodeGeoOption>? _providers;

  bool get _usable =>
      widget.api != null && LibraryNodeActions.supportsUid(widget.uid);

  Future<void> _check({bool geo = false}) async {
    if (!_usable ||
        _running ||
        _geoRunning ||
        (geo && (_provider == null || _result == null))) {
      return;
    }
    setState(() {
      if (geo) {
        _geoRunning = true;
        _geoError = null;
      } else {
        _running = true;
        _failure = null;
        _result = null;
      }
    });
    try {
      final result = await widget.api!.exitIp(
        widget.uid,
        provider: geo ? _provider! : NodeInspectionsApi.geoDisabled,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        setState(() {
          _result = result;
          if (geo && result.geoFailed) {
            _geoError = strings.geoQueryDidNotReturnAttribution;
          }
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          if (geo) {
            _geoError = strings.geoLookupFailed;
          } else {
            _failure = switch (error) {
              ApiException(statusCode: 404) => strings.nodeDoesNotExistOrNot,
              ApiException(statusCode: 504) =>
                strings.backendDetectionTimedOutTryAgain,
              _ => strings.ifYouCannotGetExportIp,
            };
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _geoRunning = false;
        });
      }
    }
  }

  Future<void> _loadProviders() async {
    if (_providers != null || _loadingProviders) return;
    setState(() {
      _loadingProviders = true;
      _geoError = null;
    });
    try {
      final providers = await widget.api!.geoOptions();
      if (!mounted) return;
      setState(() {
        _providers = providers;
        _provider =
            providers.where((p) => p.preferred).firstOrNull?.key ??
            providers.firstOrNull?.key;
      });
    } catch (_) {
      if (mounted) setState(() => _geoError = strings.readGeoProvidersFailed);
    } finally {
      if (mounted) setState(() => _loadingProviders = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final t = AckwrapTokens.of(context);
    const panelKey = ValueKey('node-exit-dialog');
    final title = strings.exportsIp(widget.name);
    final mobile = t.mobile;
    final content = Column(
      spacing: mobile ? 10 : 16,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_running)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 64),
            child: AckwrapEmptyState(
              message: strings.accessingIpServicesThroughThisNode,
              loading: true,
            ),
          )
        else if (result == null)
          _InspectionBox(
            error: _failure != null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                Text(
                  _failure == null
                      ? strings.exportIpTesting
                      : strings.failedToDetect,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Text(
                  _failure ??
                      (_usable
                          ? strings.backendEmbeddedCoreWillBeAccessed
                          : strings.currentConnectionDoesNotSupportExport),
                ),
                _InspectionButton(
                  _failure == null ? strings.startTesting : strings.recheck2,
                  icon: Icons.refresh,
                  onPressed: _usable ? _check : null,
                ),
              ],
            ),
          )
        else ...[
          if (mobile)
            _ExitSummary(result)
          else ...[
            _InspectionBox(
              warning: !result.matched,
              success: result.matched,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    result.matched
                        ? strings.ipForEntryAndExit
                        : strings.entryIpNotConsistentWithExport,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(
                    result.matched
                        ? strings.sameAddressUsedForExternalAccess
                        : strings.thereMayBeTransitNatOr,
                  ),
                ],
              ),
            ),
            _InspectionTiles([
              (strings.nodeIp, result.nodeIp),
              (strings.actualExportsIp, result.exitIp),
              (strings.nodeAddressParsing, result.resolution),
              (strings.detectionPath, strings.embeddedCoreCloudflareTrace),
            ], columns: 2),
          ],
          _geoSection(result, mobile),
          Text(
            strings.testDoesNotChangeCurrentSelector,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: t.tertiary),
          ),
        ],
      ],
    );
    if (mobile) {
      return _MobileInspection(
        panelKey: panelKey,
        title: title,
        action: result == null
            ? null
            : SizedBox.square(
                dimension: 44,
                child: IconButton(
                  tooltip: strings.recheck2,
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: _geoRunning ? null : _check,
                ),
              ),
        child: content,
      );
    }
    return AckwrapDialog(
      panelKey: panelKey,
      size: AckwrapDialogSize.large,
      focusClose: true,
      reserveScrollbarSpace: true,
      title: AckwrapFlagText(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: content,
      actions: [
        if (result != null)
          _InspectionButton(
            strings.recheck2,
            icon: Icons.refresh,
            onPressed: _geoRunning ? null : _check,
          ),
        _InspectionButton(
          strings.close,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  Widget _geoSection(NodeExitResult result, bool mobile) {
    final t = AckwrapTokens.of(context);
    void toggle() {
      setState(() => _geo = !_geo);
      if (_geo) unawaited(_loadProviders());
    }

    final query = _InspectionButton(
      _geoRunning ? strings.queries : strings.queryAttribution,
      onPressed: _geoRunning || _provider == null
          ? null
          : () => _check(geo: true),
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: mobile ? 8 : 12,
      children: [
        if (mobile)
          Semantics(
            expanded: _geo,
            child: TextButton(
              style: TextButton.styleFrom(
                foregroundColor: t.text,
                minimumSize: const Size(0, 44),
                padding: EdgeInsets.zero,
              ),
              onPressed: toggle,
              child: Row(
                children: [
                  Expanded(child: Text(strings.detailsOfIpAttributionOptional)),
                  Icon(_geo ? Icons.expand_less : Icons.expand_more),
                ],
              ),
            ),
          )
        else
          TextButton.icon(
            onPressed: toggle,
            icon: Icon(_geo ? Icons.expand_less : Icons.expand_more),
            label: Text(strings.detailsOfIpAttributionOptional),
          ),
        if (_geo) ...[
          Text(
            strings.queryWillSendExportIpTo,
            style: mobile
                ? Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: t.secondary)
                : null,
          ),
          if (_loadingProviders)
            Text(strings.readingGeoService)
          else if (_providers?.isNotEmpty == true)
            _geoControls(mobile, query)
          else
            Text(strings.geoServiceNotAvailable),
          if (_geoError case final error?)
            AckwrapNotice(
              message: error,
              isError: true,
              actionLabel: _providers == null ? strings.tryAgain : null,
              onAction: _providers == null ? _loadProviders : null,
            ),
          if (result.geo case final details?)
            _InspectionTiles([
              (strings.countryArea, details.location),
              ('ASN', details.asn),
              (strings.operatorOrganization, details.owner),
              (strings.networkWhos, details.prefix),
              (
                strings.coordinates,
                details.lat == null || details.lng == null
                    ? ''
                    : '${details.lat!.toStringAsFixed(4)}, ${details.lng!.toStringAsFixed(4)}',
              ),
              (strings.dataSources, details.source),
            ], columns: 2),
          if (!mobile)
            Align(alignment: AlignmentDirectional.centerEnd, child: query),
        ],
      ],
    );
    return mobile ? content : _InspectionBox(child: content);
  }

  Widget _geoControls(bool mobile, Widget query) {
    final select = AckwrapSelect<String>(
      label: strings.geoApi,
      showLabel: !mobile,
      contentPadding: mobile ? _MobileGeoControls.fieldPadding : null,
      value: _provider,
      items: [
        for (final p in _providers!)
          DropdownMenuItem(
            value: p.key,
            child: mobile
                ? Text(p.label, maxLines: 1, overflow: TextOverflow.ellipsis)
                : Text(p.label),
          ),
      ],
      onChanged: _geoRunning
          ? null
          : (key) => setState(() {
              _provider = key;
              _geoError = null;
            }),
    );
    return mobile ? _MobileGeoControls(select, query) : select;
  }
}

class _MobileGeoControls extends StatelessWidget {
  const _MobileGeoControls(this.provider, this.action);

  // InputDecorator paints the dense outline around its padded contents,
  // even if the outer field has a larger minimum height.
  static const fieldPadding = EdgeInsets.symmetric(horizontal: 10, vertical: 8);

  final Widget provider, action;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final em = MediaQuery.textScalerOf(context).scale(13);
      final button = ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: AckwrapTokens.of(context).fieldHeight,
        ),
        child: action,
      );
      if (bounds.maxWidth < 22 * em) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [provider, button],
        );
      }
      return Row(
        spacing: 8,
        children: [
          if (bounds.maxWidth >= 28 * em) Text(strings.geoApi),
          Expanded(child: provider),
          button,
        ],
      );
    },
  );
}

class _ExitSummary extends StatelessWidget {
  const _ExitSummary(this.result);

  final NodeExitResult result;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final styles = Theme.of(context).textTheme;
    final color = result.matched ? t.success : t.warning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text(
          strings.actualExportsIp,
          style: styles.bodySmall?.copyWith(color: t.secondary),
        ),
        Text(
          result.exitIp,
          style: styles.titleLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
        Row(
          spacing: 6,
          children: [
            Icon(
              result.matched ? Icons.check_circle_outline : Icons.info_outline,
              size: 16,
              color: color,
            ),
            Expanded(
              child: Text(
                result.matched
                    ? strings.ipForEntryAndExit
                    : strings.entryIpNotConsistentWithExport,
                style: styles.bodyMedium?.copyWith(color: color),
              ),
            ),
          ],
        ),
        if (!result.matched)
          Text(
            strings.thereMayBeTransitNatOr,
            style: styles.bodySmall?.copyWith(color: t.secondary),
          ),
        const SizedBox(height: 2),
        _InspectionTiles([
          (strings.nodeIp, result.nodeIp),
          (strings.nodeAddressParsing, result.resolution),
          (strings.detectionPath, strings.embeddedCoreCloudflareTrace),
        ], columns: 2),
      ],
    );
  }
}

class _InspectionButton extends StatelessWidget {
  const _InspectionButton(this.text, {this.icon, required this.onPressed});
  final String text;
  final IconData? icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final style = ackwrapButtonStyle(context, size: AckwrapButtonSize.action);
    return icon == null
        ? OutlinedButton(style: style, onPressed: onPressed, child: Text(text))
        : OutlinedButton.icon(
            style: style,
            onPressed: onPressed,
            icon: Icon(icon, size: 13),
            label: Text(text),
          );
  }
}

class _InspectionBox extends StatelessWidget {
  const _InspectionBox({
    required this.child,
    this.error = false,
    this.warning = false,
    this.success = false,
  });
  final Widget child;
  final bool error, warning, success;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final tone = error
        ? t.error
        : warning
        ? t.warning
        : success
        ? t.success
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tone?.withValues(alpha: .12) ?? t.base,
        borderRadius: BorderRadius.circular(t.radiusLarge),
        border: Border.all(color: tone?.withValues(alpha: .35) ?? t.border),
      ),
      child: Padding(padding: const EdgeInsets.all(13), child: child),
    );
  }
}

class _InspectionTiles extends StatelessWidget {
  const _InspectionTiles(this.items, {required this.columns});
  final List<(String, String)> items;
  final int columns;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (t.mobile) {
      final rows = items.where((item) => item.$2.isNotEmpty).toList();
      if (rows.isEmpty) return const SizedBox.shrink();
      return DecoratedBox(
        decoration: BoxDecoration(
          color: t.card,
          borderRadius: BorderRadius.circular(t.radiusMedium),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Column(
            children: [
              for (final (index, (label, value)) in rows.indexed) ...[
                if (index > 0) Divider(height: 1, color: t.line),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    spacing: 10,
                    children: [
                      Expanded(
                        flex: 3,
                        child: Text(
                          label,
                          style: TextStyle(color: t.secondary),
                        ),
                      ),
                      Expanded(
                        flex: 7,
                        child: Text(value, textAlign: TextAlign.end),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }
    return AckwrapFormColumns(
      columns: columns,
      minColumnWidth: 132,
      minViewportWidth: 640,
      children: [
        for (final (label, value) in items)
          _InspectionBox(
            child: AckwrapTableField(label, Text(value.isEmpty ? '--' : value)),
          ),
      ],
    );
  }
}
