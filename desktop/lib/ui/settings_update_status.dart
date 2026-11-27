part of 'settings_page.dart';

enum _UpdatePhase {
  idle,
  checking,
  checkError,
  current,
  available,
  unsupported,
  installing,
  installError;

  const _UpdatePhase();

  String get label => switch (this) {
    idle => strings.notYetInspected,
    checking => strings.checking2,
    checkError => strings.checkFailed,
    current => strings.checkComplete,
    available => strings.newVersionFound,
    unsupported => strings.notAvailableOnline,
    installing => strings.installing,
    installError => strings.installationFailed,
  };
}

class _UpdateStatusCard extends StatefulWidget {
  const _UpdateStatusCard({super.key, required this.api});

  final DesktopSettingsApi? api;

  @override
  State<_UpdateStatusCard> createState() => _UpdateStatusCardState();
}

class _UpdateStatusCardState extends State<_UpdateStatusCard> {
  final _logScroll = ScrollController(keepScrollOffset: false);
  AppInstallObservation? _observed;
  AppReleaseCheck? _release;
  Timer? _statusTimer;
  var _reading = false;
  var _checking = false;
  var _checked = false;
  var _checkFailed = false;
  var _statusUnavailable = false;

  bool get _installing => _observed?.updating == true;
  bool get _canCheck =>
      widget.api != null && !_reading && !_checking && !_installing;

  _UpdatePhase get _phase {
    if (_checking) return _UpdatePhase.checking;
    if (_checkFailed) return _UpdatePhase.checkError;
    if (_installing) return _UpdatePhase.installing;
    if (_observed?.failed == true) return _UpdatePhase.installError;
    final release = _release;
    if (release == null) return _UpdatePhase.idle;
    if (!release.available) return _UpdatePhase.current;
    return release.canInstall
        ? _UpdatePhase.available
        : _UpdatePhase.unsupported;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_readStatus());
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    _logScroll.dispose();
    super.dispose();
  }

  void _scheduleStatusRead() {
    _statusTimer?.cancel();
    if (mounted && _installing) {
      _statusTimer = Timer(const Duration(seconds: 3), _readStatus);
    }
  }

  Future<void> _readStatus() async {
    final api = widget.api;
    if (api == null || _reading || _checking) return;
    setState(() => _reading = true);
    try {
      final value = await api.getAppInstallObservation();
      if (!mounted) return;
      setState(() {
        if (_observed != null &&
            (_observed!.version != value.version ||
                (_observed!.updating && !value.updating))) {
          // Previously checked release metadata can describe the old
          // installation. Don't auto-check after a service restart.
          _release = null;
          _checked = false;
          _checkFailed = false;
        }
        _observed = value;
        _statusUnavailable = false;
      });
    } catch (_) {
      if (mounted) setState(() => _statusUnavailable = true);
    } finally {
      if (mounted) {
        setState(() => _reading = false);
        _scheduleStatusRead();
      }
    }
  }

  Future<void> _check() async {
    final api = widget.api;
    if (api == null || !_canCheck) return;
    setState(() {
      _checking = true;
      _checkFailed = false;
    });
    try {
      final value = await api.checkAppRelease();
      if (!mounted) return;
      setState(() {
        _release = value;
        _observed = value.install;
        _statusUnavailable = false;
      });
    } catch (_) {
      if (mounted) setState(() => _checkFailed = true);
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
          _checked = true;
        });
        _scheduleStatusRead();
      }
    }
  }

  Future<void> _copyNotes(Uri url) async {
    try {
      await Clipboard.setData(ClipboardData(text: url.toString()));
      if (!mounted) return;
      AckwrapToastHost.show(context, strings.releaseNoteLinkHasBeenCopied);
    } catch (_) {
      if (!mounted) return;
      AckwrapToastHost.show(
        context,
        strings.copyReleaseNotesLinkFailed,
        kind: AckwrapToastKind.error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final phase = _phase;
    final release = _release;
    final observed = _observed;
    final hasFailure =
        phase == _UpdatePhase.installError ||
        phase == _UpdatePhase.checkError ||
        _statusUnavailable;
    final message = switch (phase) {
      _UpdatePhase.checkError => strings.canNotCheckUpdateTryAgain,
      _UpdatePhase.installError => strings.lastUpdateInstallationFailed,
      _ when _statusUnavailable =>
        _installing
            ? strings.itNotPossibleToReadInstallation
            : strings.readBackendUpdateStatusFailed,
      _UpdatePhase.installing => strings.updateBeingInstalledWait,
      _ when widget.api == null => strings.youCanCheckUpdateWhenYou,
      _ => release?.message,
    };
    return _SettingsCard(
      key: const ValueKey('update-version-card'),
      gradient: RadialGradient(
        center: const Alignment(.83, -.73),
        radius: .83,
        colors: [
          Color.alphaBlend(
            t.accentWash.withValues(alpha: t.dark ? .11 : .065),
            t.card,
          ),
          Color.alphaBlend(
            t.accentWash.withValues(alpha: t.dark ? .041 : .024),
            t.card,
          ),
          t.card,
        ],
        stops: const [0, .55, 1],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _UpdateHeader(phase: phase),
          const SizedBox(height: 24),
          AckwrapFormColumns(
            columns: 2,
            children: [
              _UpdateVersionTile(
                key: const ValueKey('update-current-version'),
                title: strings.currentVersion,
                version: observed?.version,
                detail: release == null
                    ? (observed == null ? strings.waitingForCheck : '/')
                    : '${release.platform} / ${release.architecture}',
              ),
              _UpdateVersionTile(
                key: const ValueKey('update-latest-version'),
                title: strings.latestVersion,
                version: release?.latest,
                detail: _updatePublishedAt(release?.publishedAt),
                highlight: true,
              ),
            ],
          ),
          if (message != null) ...[
            const SizedBox(height: 16),
            DecoratedBox(
              key: const ValueKey('update-message'),
              decoration: BoxDecoration(
                color: hasFailure ? t.errorWash : t.accentWash,
                borderRadius: BorderRadius.circular(t.radiusMedium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    style: _settingCaption(
                      context,
                      color: hasFailure ? t.error : t.accent,
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (observed != null && observed.log.isNotEmpty) ...[
            const SizedBox(height: 16),
            _UpdateInstallLog(controller: _logScroll, text: observed.log),
          ],
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 102),
                child: AckwrapActionButton(
                  key: const ValueKey('update-check'),
                  label: _checked ? strings.recheck : strings.checkForUpdates,
                  icon: Icons.refresh_rounded,
                  size: AckwrapButtonSize.regular,
                  onPressed: _canCheck ? _check : null,
                ),
              ),
              if (_statusUnavailable && !_installing)
                AckwrapActionButton(
                  label: strings.rereadStatus,
                  size: AckwrapButtonSize.regular,
                  onPressed: _reading || _checking ? null : _readStatus,
                ),
              if (!_checkFailed && !_installing && release?.available == true)
                Tooltip(
                  message: strings.desktopOnlyChecksVersionDownloadsAnd,
                  child: AckwrapActionButton(
                    key: const ValueKey('update-install-read-only'),
                    label: strings.updateToV((release!.latest).toString()),
                    icon: Icons.file_download_outlined,
                    variant: AckwrapButtonVariant.primary,
                    size: AckwrapButtonSize.regular,
                    onPressed: null,
                  ),
                ),
              if (release?.releaseNotes case final notes?)
                AckwrapActionButton(
                  key: const ValueKey('update-copy-notes'),
                  label: strings.copyCaptionLink,
                  icon: Icons.open_in_new_rounded,
                  variant: AckwrapButtonVariant.ghost,
                  size: AckwrapButtonSize.table,
                  onPressed: () => _copyNotes(notes),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UpdateHeader extends StatelessWidget {
  const _UpdateHeader({required this.phase});

  final _UpdatePhase phase;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final (ink, fill) = switch (phase) {
      _UpdatePhase.checkError ||
      _UpdatePhase.installError => (t.error, t.errorWash),
      _UpdatePhase.available ||
      _UpdatePhase.unsupported ||
      _UpdatePhase.installing => (t.warning, t.warning.withValues(alpha: .12)),
      _ => (t.secondary, t.sidebarHover),
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        // The icon's flex width shrinks with the two-line header copy at
        // 1024px and at the narrowest stacked layout.
        final naturalText = MediaQuery.textScalerOf(context).scale(314);
        final iconWidth =
            (44 * (constraints.maxWidth - 12) / (44 + naturalText)).clamp(
              32.0,
              44.0,
            );
        return Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 16,
          runSpacing: 16,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 12,
              children: [
                Container(
                  width: iconWidth,
                  height: 44,
                  decoration: BoxDecoration(
                    color: t.accentWash,
                    borderRadius: BorderRadius.circular(t.radiusLarge),
                  ),
                  child: Icon(
                    Icons.rocket_launch_outlined,
                    size: 22,
                    color: t.accent,
                  ),
                ),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          strings.ackwrapUpdate,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      Text(
                        strings.webuiBackendAndEmbeddedSingBox,
                        style: _settingCaption(context),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Semantics(
              liveRegion: true,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  child: Text(
                    phase.label,
                    key: const ValueKey('update-state'),
                    style: _settingCaption(
                      context,
                      color: ink,
                    ).copyWith(fontWeight: FontWeight.w500),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _UpdateVersionTile extends StatelessWidget {
  const _UpdateVersionTile({
    super.key,
    required this.title,
    required this.version,
    required this.detail,
    this.highlight = false,
  });

  final String title, detail;
  final String? version;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusLarge),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: _settingCaption(context, color: t.tertiary)),
          const SizedBox(height: 8),
          Text(
            'v${version ?? '--'}',
            style: _settingLabel(context, large: true).copyWith(
              fontSize: 20,
              height: 28 / 20,
              fontWeight: FontWeight.w600,
              fontFamily: 'Consolas',
              color: highlight ? t.accent : t.text,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(detail, style: _settingCaption(context)),
        ],
      ),
    );
  }
}

String _updatePublishedAt(DateTime? value) {
  if (value == null) return '--';
  final local = value.toLocal();
  String pad(int value) => value.toString().padLeft(2, '0');
  return '${local.year}/${local.month}/${local.day} '
      '${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
}

class _UpdateInstallLog extends StatelessWidget {
  const _UpdateInstallLog({required this.controller, required this.text});

  final ScrollController controller;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final caption = _settingCaption(context);
    return Container(
      key: const ValueKey('update-install-log'),
      decoration: BoxDecoration(
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(t.radiusMedium),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              strings.installLog,
              style: caption.copyWith(fontWeight: FontWeight.w500),
            ),
          ),
          Divider(height: 1, thickness: 1, color: t.border),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 208),
            child: AckwrapScrollbar(
              controller: controller,
              child: SingleChildScrollView(
                controller: controller,
                primary: false,
                padding: const EdgeInsets.all(12),
                child: SelectionArea(
                  child: Text(
                    text,
                    style: caption.copyWith(
                      fontFamily: 'Consolas',
                      height: 20 / 12,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
