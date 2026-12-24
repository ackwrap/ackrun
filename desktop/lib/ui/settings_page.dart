import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:math' as math;

import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/foundation.dart'
    show listEquals, setEquals, ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../ackwrap_api.dart' show ApiException, RealtimeEvent;
import '../desktop_settings_api.dart';
import '../desktop_preferences.dart';
import 'desktop_viewport.dart';
import '../l10n/desktop_language.dart';
import '../library_label.dart';
import '../mcp_client_installer.dart';
import 'desktop_session.dart' show describeEndpoint, ManagedMode;
import 'source_widgets.dart' show SourceDialogScope;
import 'workspace_page_insets.dart';

part 'settings_connectivity.dart';
part 'settings_language.dart';
part 'settings_motion.dart';
part 'settings_forms.dart';
part 'settings_geo_providers.dart';
part 'settings_network.dart';
part 'settings_network_panels.dart';
part 'settings_ntp.dart';
part 'settings_core_geo.dart';
part 'settings_traffic_bypass.dart';
part 'settings_bypass_list.dart';
part 'settings_experimental.dart';
part 'settings_experimental_controls.dart';
part 'settings_update.dart';
part 'settings_update_status.dart';
part 'settings_update_preferences.dart';
part 'settings_mcp.dart';
part 'settings_mcp_fields.dart';

enum SettingsCategory {
  general(Icons.settings_outlined),
  network(Icons.verified_user_outlined),
  bypass(Icons.gpp_bad_outlined),
  experimental(Icons.science_outlined),
  update(Icons.refresh_rounded),
  mcp(Icons.power_outlined);

  const SettingsCategory(this.icon);

  final IconData icon;

  String get label => switch (this) {
    general => strings.generalSettings,
    network => strings.networkAndFirewall,
    bypass => strings.trafficExclusions,
    experimental => strings.experimentalSettings,
    update => strings.checkForUpdates,
    mcp => 'MCP',
  };
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.api,
    required this.endpoint,
    this.onConnection,
    this.initialCategory = SettingsCategory.general,
    this.refreshRevision = 0,
    this.networkEvents,
    this.networkCoreOperationPending = false,
    this.bypassCoreStopped = false,
    this.onOpenOverview,
    this.onOpenCoreLogs,
    this.languagePreference,
    this.simplifiedMotion = false,
    this.onSimplifiedMotionChanged,
  });

  final DesktopSettingsApi? api;
  final Uri? endpoint;
  final VoidCallback? onConnection;
  final SettingsCategory initialCategory;
  final int refreshRevision;
  final Stream<RealtimeEvent>? networkEvents;
  final bool networkCoreOperationPending;
  final bool bypassCoreStopped;
  final VoidCallback? onOpenOverview, onOpenCoreLogs;
  final DesktopLanguagePreference? languagePreference;
  final bool simplifiedMotion;
  final Future<void> Function(bool)? onSimplifiedMotionChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _scroll = ScrollController();
  late var _category = widget.initialCategory;
  var _refresh = 0;
  var _overflow = false;

  void _select(SettingsCategory category) {
    if (_category == category) return;
    setState(() => _category = category);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final screen = MediaQuery.sizeOf(context).width;
    final narrow = screen < 640;
    final inset = screen >= 1024 ? 28.0 : (narrow ? 16.0 : 24.0);
    final endpoint = widget.endpoint;
    final mobile = SystemVpnScope.maybeOf(context) != null;
    final languagePreference = widget.languagePreference;
    final bottom = _category == SettingsCategory.general ? 28.0 : 0.0;
    final categoryTabs = [
      for (final category in SettingsCategory.values)
        AckwrapChoice(
          key: ValueKey('settings-${category.name}'),
          label: category.label,
          icon: category.icon,
          tab: true,
          selected: category == _category,
          onPressed: () => _select(category),
        ),
    ];
    final categories = Semantics(
      container: true,
      explicitChildNodes: true,
      label: strings.setCategories,
      child: t.glass || (mobile && narrow)
          ? SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              primary: false,
              child: AckwrapTabStrip(
                key: const ValueKey('settings-categories'),
                selected: _category.index,
                wrap: false,
                children: categoryTabs,
              ),
            )
          : Wrap(
              key: const ValueKey('settings-categories'),
              spacing: 6,
              runSpacing: 6,
              children: categoryTabs,
            ),
    );
    final trailingActions = [
      if (_category == SettingsCategory.general && widget.api != null)
        AckwrapIconAction(
          label: strings.rereadGeneralSettings,
          icon: Icons.refresh_rounded,
          size: AckwrapButtonSize.small,
          variant: AckwrapButtonVariant.ghost,
          onPressed: () => setState(() => _refresh++),
        ),
      if (widget.onConnection != null)
        Tooltip(
          message: endpoint == null
              ? strings.noManagementAddressSet
              : describeEndpoint(endpoint),
          child: AckwrapActionButton(
            key: const ValueKey('settings-connection'),
            label: strings.connectionSettings,
            icon: Icons.settings_ethernet_rounded,
            size: AckwrapButtonSize.toolbar,
            variant: AckwrapButtonVariant.ghost,
            onPressed: widget.onConnection,
          ),
        ),
    ];
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (note) {
        if (note.depth == 0 && note.metrics.axis == Axis.vertical) {
          final overflow = note.metrics.maxScrollExtent > .5;
          if (_overflow != overflow) setState(() => _overflow = overflow);
        }
        return false;
      },
      child: AckwrapScrollbar(
        controller: _scroll,
        thumbColor: t.pageScrollThumb,
        child: SingleChildScrollView(
          key: const ValueKey('settings-scroll'),
          controller: _scroll,
          primary: false,
          padding:
              WorkspacePageInsets.maybeOf(context)?.copyWith(bottom: bottom) ??
              EdgeInsets.fromLTRB(
                inset,
                narrow ? 16 : 20,
                inset + (_overflow ? 15 : 0),
                bottom,
              ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (mobile && narrow && widget.onConnection == null)
                Row(
                  spacing: 6,
                  children: [
                    Expanded(child: categories),
                    ...trailingActions,
                  ],
                )
              else
                OverflowBar(
                  spacing: 8,
                  alignment: MainAxisAlignment.spaceBetween,
                  overflowSpacing: 8,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    categories,
                    if (trailingActions.isNotEmpty)
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: trailingActions,
                      ),
                  ],
                ),
              SizedBox(height: mobile && narrow ? 10 : 24),
              if (_category == SettingsCategory.general &&
                  languagePreference != null) ...[
                _DesktopLanguageSetting(preference: languagePreference),
                SizedBox(height: mobile ? 10 : 16),
              ],
              if (_category == SettingsCategory.general && !mobile)
                if (DesktopViewport.maybeOf(context) case final display?) ...[
                  _DesktopDisplaySetting(display),
                  const SizedBox(height: 16),
                ],
              if (_category == SettingsCategory.general &&
                  widget.onSimplifiedMotionChanged != null) ...[
                _DesktopMotionSetting(
                  value: widget.simplifiedMotion,
                  onChanged: widget.onSimplifiedMotionChanged!,
                ),
                SizedBox(height: mobile ? 10 : 16),
              ],
              Visibility(
                visible: _category == SettingsCategory.general,
                maintainState: true,
                child: _GeneralSettings(
                  api: widget.api,
                  revision: widget.refreshRevision + _refresh,
                ),
              ),
              if (_category == SettingsCategory.network)
                _NetworkSettings(
                  key: ObjectKey(widget.api),
                  api: widget.api,
                  coreOperationPending: widget.networkCoreOperationPending,
                  events: widget.networkEvents,
                  onOpenOverview: widget.onOpenOverview,
                  onOpenCoreLogs: widget.onOpenCoreLogs,
                  onOpenBypass: () => _select(SettingsCategory.bypass),
                )
              else if (_category == SettingsCategory.bypass)
                _TrafficBypassPane(
                  key: ObjectKey(widget.api),
                  api: widget.api,
                  coreStopped: widget.bypassCoreStopped,
                  onOpenNetwork: () => _select(SettingsCategory.network),
                )
              else if (_category == SettingsCategory.experimental)
                _ExperimentalPane(key: ObjectKey(widget.api), api: widget.api)
              else if (_category == SettingsCategory.update)
                _AppUpdatePane(key: ObjectKey(widget.api), api: widget.api)
              else if (_category == SettingsCategory.mcp)
                McpSettingsPane(
                  key: ValueKey((widget.api, endpoint)),
                  api: widget.api,
                  endpoint: endpoint,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GeneralSettings extends StatefulWidget {
  const _GeneralSettings({required this.api, required this.revision});

  final DesktopSettingsApi? api;
  final int revision;

  @override
  State<_GeneralSettings> createState() => _GeneralSettingsState();
}

class _GeneralSettingsState extends State<_GeneralSettings> {
  final _connectivity = GlobalKey();
  final _providers = GlobalKey();
  final _ntp = GlobalKey();
  final _core = GlobalKey();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Keep the four states mounted when the paired grid stacks.
      final mobile = SystemVpnScope.maybeOf(context) != null;
      final twoColumns =
          MediaQuery.sizeOf(context).width >= 1024 &&
          constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(696);
      final api = widget.api;
      final revision = widget.revision;
      final connectivity = _ConnectivityPane(
        key: _connectivity,
        api: api,
        revision: revision,
      );
      final providers = _GeoProvidersPane(
        key: _providers,
        api: api,
        revision: revision,
      );
      final ntp = _NtpPane(key: _ntp, api: api, revision: revision);
      final core = _CoreAndGeoPane(key: _core, api: api, revision: revision);
      return Column(
        key: const ValueKey('settings-general-grid'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: mobile ? 10 : 16,
        children: twoColumns
            ? [
                _SettingsPair(first: connectivity, second: providers),
                _SettingsPair(first: ntp, second: core, stretchSecond: false),
              ]
            : [connectivity, providers, ntp, core],
      );
    },
  );
}
