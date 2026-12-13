part of 'overview_page.dart';

Future<void> _openNetworkCheckupDialog(
  BuildContext context,
  DesktopSession session,
  DashboardProbe probe,
) => showDialog<void>(
  context: context,
  builder: (context) => _NetworkCheckupDialog(session: session, probe: probe),
);

class _NetworkCheckupDialog extends StatefulWidget {
  const _NetworkCheckupDialog({required this.session, required this.probe});

  final DesktopSession session;
  final DashboardProbe probe;

  @override
  State<_NetworkCheckupDialog> createState() => _NetworkCheckupDialogState();
}

class _NetworkCheckupDialogState extends State<_NetworkCheckupDialog> {
  static const _hostRequestTimeout = Duration(seconds: 15);

  var _loading = false;
  var _runId = 0;
  Timer? _hostTimeout;
  Completer<Object?>? _pendingHost;
  String? _hostError;
  Map<String, Object?>? _hostData;
  String? _clientIPv4;
  String? _clientIPv6;
  String? _clientSummary;

  @override
  void initState() {
    super.initState();
    unawaited(_runCheckup());
  }

  void _cancelPendingHost() {
    _hostTimeout?.cancel();
    _hostTimeout = null;
    final pending = _pendingHost;
    _pendingHost = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete(null);
    }
  }

  @override
  void dispose() {
    ++_runId;
    _cancelPendingHost();
    super.dispose();
  }

  bool _isTimeoutError(Object err) => switch (err) {
    TimeoutException() => true,
    ApiException(statusCode: 408 || 504) => true,
    ApiException(:final message) =>
      message == strings.ackwrapApiRequestsTimeout ||
          message.toLowerCase().contains('timed out') ||
          message.toLowerCase().contains('timeout') ||
          message.contains('超时'),
    _ => false,
  };

  Future<void> _runCheckup() async {
    final request = widget.session.workspaceRequest;
    if (request == null) return;
    _cancelPendingHost();
    final runId = ++_runId;
    setState(() {
      _loading = true;
      _hostError = null;
      _hostData = null;
      _clientIPv4 = null;
      _clientIPv6 = null;
      _clientSummary = null;
    });

    final hostFuture = () async {
      final completer = Completer<Object?>();
      _pendingHost = completer;
      _hostTimeout = Timer(_hostRequestTimeout, () {
        if (!completer.isCompleted) {
          completer.completeError(
            TimeoutException('network checkup timed out', _hostRequestTimeout),
          );
        }
      });
      unawaited(
        request(
          ManagementRoute.postRuntimeNetworkCheckup.method,
          ManagementRoute.postRuntimeNetworkCheckup.bind(const {}),
        ).then(
          (value) {
            if (!completer.isCompleted) completer.complete(value);
          },
          onError: (Object err, StackTrace st) {
            if (!completer.isCompleted) completer.completeError(err, st);
          },
        ),
      );
      try {
        final raw = await completer.future;
        if (!mounted || runId != _runId) return;
        final data = _asMap(raw);
        if (data['egress'] is! Map || data['core_running'] is! bool) {
          setState(() => _hostError = strings.networkCheckupRequestFailed);
          return;
        }
        setState(() => _hostData = data);
      } catch (err) {
        if (!mounted || runId != _runId) return;
        setState(() {
          _hostError = switch (err) {
            ApiException(statusCode: 401 || 403) =>
              strings.accessDeniedCheckTotokenInConnection,
            ApiException(statusCode: 409) => strings.networkCheckupCoreChanged,
            _ when _isTimeoutError(err) =>
              strings.backendDetectionTimedOutTryAgain,
            _ => strings.networkCheckupRequestFailed,
          };
        });
      } finally {
        if (identical(_pendingHost, completer)) {
          _hostTimeout?.cancel();
          _hostTimeout = null;
          _pendingHost = null;
        }
      }
    }();

    final clientV4Future = () async {
      try {
        final reading = await widget.probe(DashboardProbeTarget.ipv4);
        if (!mounted || runId != _runId) return;
        setState(() {
          _clientIPv4 = reading.address;
          _clientSummary = reading.details?.summary;
        });
      } catch (_) {}
    }();

    final clientV6Future = () async {
      try {
        final reading = await widget.probe(DashboardProbeTarget.ipv6);
        if (!mounted || runId != _runId) return;
        setState(() => _clientIPv6 = reading.address);
      } catch (_) {}
    }();

    await Future.wait([hostFuture, clientV4Future, clientV6Future]);
    if (mounted && runId == _runId) {
      setState(() => _loading = false);
    }
  }

  Map<String, Object?> _asMap(Object? value) {
    if (value is Map<String, Object?>) return value;
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), v));
    }
    return const {};
  }

  List<Map<String, Object?>> _asList(Object? value) {
    if (value is! List) return const [];
    return value.map(_asMap).toList(growable: false);
  }

  String _str(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is String ? value : '';
  }

  bool get _ipv4Mismatch {
    final data = _hostData;
    if (data == null || data['core_running'] != true) return false;
    final egress = _asMap(data['egress']);
    if (egress['available'] != true) return false;
    final hostV4 = _str(egress, 'ipv4');
    final clientV4 = _clientIPv4 ?? '';
    return hostV4.isNotEmpty && clientV4.isNotEmpty && hostV4 != clientV4;
  }

  bool get _ipv6Mismatch {
    final data = _hostData;
    if (data == null || data['core_running'] != true) return false;
    final egress = _asMap(data['egress']);
    if (egress['available'] != true) return false;
    final hostV6 = _str(egress, 'ipv6');
    final clientV6 = _clientIPv6 ?? '';
    if (clientV6.isEmpty) return false;
    if (hostV6.isNotEmpty) return hostV6 != clientV6;
    return _str(data, 'probe_path') == 'core_default' &&
        _str(egress, 'ipv4').isNotEmpty;
  }

  String _ipv6ProbeLabel(Map<String, Object?> egress) {
    final address = _str(egress, 'ipv6');
    if (address.isNotEmpty) return address;
    return switch (_str(egress, 'ipv6_error')) {
      '' => '',
      'unsupported_address_family' => strings.networkCheckupIpv6Unsupported,
      'network_unreachable' => strings.networkCheckupIpv6Unreachable,
      'timeout' => strings.requestTimeout,
      'connection_reset' ||
      'connection_closed' ||
      'connection_refused' => strings.networkCheckupIpv6ConnectionFailed,
      _ => strings.networkCheckupIpv6ProbeFailed,
    };
  }

  (Color, IconData, String) _verdict(BuildContext context) {
    final t = AckwrapTokens.of(context);
    if (_loading) {
      return (
        t.secondary,
        Icons.hourglass_top_rounded,
        strings.networkCheckupChecking,
      );
    }
    final data = _hostData;
    final incomplete = (
      t.warning,
      Icons.info_outline_rounded,
      strings.networkCheckupVerdictIncomplete,
    );
    if (data == null) return incomplete;
    if (data['core_running'] != true) {
      return (
        t.warning,
        Icons.info_outline_rounded,
        strings.networkCheckupVerdictCoreStopped,
      );
    }
    final egress = _asMap(data['egress']);
    if (egress['available'] != true) return incomplete;
    final direct = _asMap(data['direct_egress']);
    final resolvers = _asList(data['resolvers']);
    final targets = _asList(data['targets']);
    final probePath = _str(data, 'probe_path');
    final hostV4 = _str(egress, 'ipv4');
    final hostV6 = _str(egress, 'ipv6');
    final clientV4 = _clientIPv4 ?? '';
    final clientV6 = _clientIPv6 ?? '';
    final directV4 = _str(direct, 'ipv4');
    final egressCountry = _str(egress, 'country').toUpperCase();

    if (_ipv4Mismatch) {
      return (
        t.error,
        Icons.gpp_bad_outlined,
        strings.networkCheckupVerdictMismatch,
      );
    }
    if (_ipv6Mismatch) {
      return (
        t.warning,
        Icons.warning_amber_rounded,
        strings.networkCheckupVerdictIpv6,
      );
    }
    if (probePath == 'core_default' &&
        egressCountry.isNotEmpty &&
        egressCountry != 'CN' &&
        resolvers.any((r) => _str(r, 'country').toUpperCase() == 'CN')) {
      return (
        t.warning,
        Icons.warning_amber_rounded,
        strings.networkCheckupVerdictDnsLeak,
      );
    }
    if (probePath == 'core_default' &&
        hostV4.isNotEmpty &&
        directV4.isNotEmpty &&
        hostV4 == directV4) {
      return (
        t.warning,
        Icons.warning_amber_rounded,
        strings.networkCheckupVerdictSameAsDirect,
      );
    }
    if (targets.any((item) => _str(item, 'state') != 'ok')) {
      return (
        t.warning,
        Icons.warning_amber_rounded,
        strings.networkCheckupVerdictTargetsIssue,
      );
    }
    if ((hostV4.isEmpty && hostV6.isEmpty) ||
        hostV4 != clientV4 ||
        hostV6 != clientV6 ||
        _str(data, 'dns_error').isNotEmpty ||
        resolvers.isEmpty ||
        targets.isEmpty ||
        (probePath == 'core_default' &&
            hostV4.isNotEmpty &&
            directV4.isEmpty)) {
      return incomplete;
    }
    return (
      t.success,
      Icons.verified_user_outlined,
      strings.networkCheckupVerdictOk,
    );
  }

  Widget _kvRow(String label, String value, {Color? valueColor}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: AckwrapTokens.of(context).secondary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            value.isEmpty ? strings.networkCheckupNotDetected : value,
            textAlign: TextAlign.end,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: valueColor,
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final (verdictColor, verdictIcon, verdictText) = _verdict(context);
    final data = _hostData;
    final egress = _asMap(data?['egress']);
    final direct = _asMap(data?['direct_egress']);
    final resolvers = _asList(data?['resolvers']);
    final targets = _asList(data?['targets']);
    final probePath = _str(data ?? const {}, 'probe_path');

    final viewportWidth = MediaQuery.sizeOf(context).width;
    final scale = MediaQuery.textScalerOf(context);
    final narrowDialog = viewportWidth < 480;
    final horizontalInset = narrowDialog ? 14.0 : 40.0;
    final titleStart = narrowDialog ? 14.0 : 20.0;
    final dialogWidth = math.min(680.0, viewportWidth - horizontalInset * 2);
    final availableTitleWidth = dialogWidth - titleStart - 12.0;
    final stackActions = availableTitleWidth < scale.scale(360);

    final runAgainButton = TextButton.icon(
      onPressed: _loading ? null : _runCheckup,
      icon: _loading
          ? const SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh_rounded, size: 15),
      label: Text(
        _loading
            ? strings.networkCheckupChecking
            : strings.networkCheckupRunAgain,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    final closeButton = IconButton(
      tooltip: strings.close,
      onPressed: () => Navigator.of(context).pop(),
      icon: const Icon(Icons.close_rounded, size: 18),
    );
    final heading = Row(
      children: [
        Icon(Icons.verified_user_outlined, size: 18, color: t.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            strings.networkCheckupTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
        ),
        if (!stackActions) runAgainButton,
        closeButton,
      ],
    );

    return AlertDialog(
      insetPadding: narrowDialog
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      titlePadding: EdgeInsets.fromLTRB(titleStart, 14, 12, 8),
      contentPadding: EdgeInsets.fromLTRB(
        titleStart,
        8,
        titleStart,
        16,
      ),
      title: stackActions
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                heading,
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: runAgainButton,
                ),
              ],
            )
          : heading,
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                strings.networkCheckupSubtitle,
                style: TextStyle(fontSize: 12, color: t.secondary),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: verdictColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: verdictColor.withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(verdictIcon, size: 16, color: verdictColor),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        verdictText,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: verdictColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 500;
                  final hostCard = _buildHostCard(
                    context,
                    egress: egress,
                    direct: direct,
                    resolvers: resolvers,
                    probePath: probePath,
                  );
                  final clientCard = _buildClientCard(context);
                  if (wide) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: hostCard),
                        const SizedBox(width: 10),
                        Expanded(child: clientCard),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      hostCard,
                      const SizedBox(height: 10),
                      clientCard,
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: t.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      strings.networkCheckupTargets,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_loading && targets.isEmpty)
                      Text(
                        strings.networkCheckupChecking,
                        style: TextStyle(fontSize: 12, color: t.secondary),
                      )
                    else
                      for (final item in targets)
                        _buildTargetRow(context, item),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHostCard(
    BuildContext context, {
    required Map<String, Object?> egress,
    required Map<String, Object?> direct,
    required List<Map<String, Object?>> resolvers,
    required String probePath,
  }) {
    final t = AckwrapTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  strings.networkCheckupHostCore,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (probePath.isNotEmpty)
                Text(
                  probePath == 'core_default'
                      ? strings.networkCheckupCoreDefault
                      : strings.networkCheckupDirectPath,
                  style: TextStyle(fontSize: 11, color: t.secondary),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (_hostError != null)
            Text(_hostError!, style: TextStyle(fontSize: 12, color: t.error))
          else ...[
            _kvRow('IPv4', _str(egress, 'ipv4')),
            _kvRow('IPv6', _ipv6ProbeLabel(egress)),
            if (_str(egress, 'outbound').isNotEmpty)
              _kvRow(strings.networkCheckupOutbound, _str(egress, 'outbound')),
            if (_str(direct, 'ipv4').isNotEmpty)
              _kvRow(strings.networkCheckupDirectIpv4, _str(direct, 'ipv4')),
            const Divider(height: 14),
            Text(
              strings.networkCheckupDnsResolvers,
              style: TextStyle(fontSize: 11, color: t.secondary),
            ),
            const SizedBox(height: 4),
            if (_str(_hostData ?? const {}, 'dns_error').isNotEmpty)
              Text(
                _hostData?['dns_error'] == 'dns_no_resolvers'
                    ? strings.networkCheckupNoResolvers
                    : strings.networkCheckupDnsFailed,
                style: TextStyle(fontSize: 12, color: t.warning),
              )
            else if (resolvers.isEmpty)
              Text(
                _loading
                    ? strings.networkCheckupChecking
                    : strings.networkCheckupNotDetected,
                style: TextStyle(fontSize: 12, color: t.secondary),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final r in resolvers)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: t.inset,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        [
                          _str(r, 'ip'),
                          if (_str(r, 'country').isNotEmpty) _str(r, 'country'),
                        ].join(' · '),
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildClientCard(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            strings.networkCheckupClientSide,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          _kvRow(
            'IPv4',
            _clientIPv4 ?? '',
            valueColor: _ipv4Mismatch ? t.error : null,
          ),
          _kvRow(
            'IPv6',
            _clientIPv6 ?? '',
            valueColor: _ipv6Mismatch ? t.warning : null,
          ),
          if ((_clientSummary ?? '').isNotEmpty) _kvRow('Geo', _clientSummary!),
        ],
      ),
    );
  }

  Widget _buildTargetRow(BuildContext context, Map<String, Object?> item) {
    final t = AckwrapTokens.of(context);
    final state = _str(item, 'state');
    final stage = switch (_str(item, 'stage')) {
      'dns' => 'DNS',
      'tls' => 'TLS',
      'connection' => strings.networkCheckupStageConnection,
      _ => strings.networkCheckupStageResponse,
    };
    final status = item['http_status'];
    final duration = item['duration_ms'];
    final observed = [
      _str(item, 'observed_ip'),
      _str(item, 'country'),
      _str(item, 'colo'),
      _str(item, 'protocol'),
    ].where((s) => s.isNotEmpty).join(' · ');
    final (color, label) = switch (state) {
      'ok' => (t.success, strings.networkCheckupReachable),
      'blocked' => (t.warning, strings.networkCheckupBlocked),
      _ => (t.error, strings.networkCheckupFailed),
    };
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        status is int && status > 0 ? '$label · $status' : label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
    final timing = Text(
      '$stage · ${duration ?? 0}ms',
      style: TextStyle(fontSize: 11, color: t.secondary),
    );
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final compactRow =
        viewportWidth < MediaQuery.textScalerOf(context).scale(380);
    final titleInfo = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _str(item, 'name'),
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(
          observed.isNotEmpty ? observed : _str(item, 'host'),
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11, color: t.secondary),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: compactRow
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                titleInfo,
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [badge, timing],
                ),
              ],
            )
          : Row(
              children: [
                Expanded(child: titleInfo),
                const SizedBox(width: 8),
                badge,
                const SizedBox(width: 6),
                timing,
              ],
            ),
    );
  }
}
