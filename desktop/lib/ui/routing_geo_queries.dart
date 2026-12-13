part of 'routing_page.dart';

class _GeoQueryFields extends StatefulWidget {
  const _GeoQueryFields({
    required this.asset,
    required this.api,
    required this.dialogs,
    required this.enabled,
  });

  final DesktopGeoAsset asset;
  final RoutingApi api;
  final SourceDialogScope dialogs;
  final bool enabled;

  @override
  State<_GeoQueryFields> createState() => _GeoQueryFieldsState();
}

class _GeoQueryFieldsState extends State<_GeoQueryFields> {
  final _form = GlobalKey<FormState>();
  final _input = TextEditingController();
  String _dns = 'aliyun-doh';
  bool _looking = false;
  String? _error;
  bool get _ip => widget.asset.type == 'GeoIP';

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
    if (_looking ||
        !widget.enabled ||
        widget.dialogs.isOpen ||
        !_form.currentState!.validate()) {
      return;
    }
    final input = _input.text.trim(), dns = _dns;
    setState(() {
      _looking = true;
      _error = null;
    });
    try {
      if (_ip) {
        final result = await widget.api.lookupGeo(input, dns);
        if (!mounted) return;
        await widget.dialogs.show<void>(
          context,
          (_) => _GeoLookupDialog(result: result),
          dismissible: true,
        );
      } else {
        final page = await widget.api.lookupGeoSite(input);
        if (!mounted) return;
        await widget.dialogs.show<void>(
          context,
          (_) => _GeoSiteDialog(
            initial: page,
            read: (tag, offset) =>
                widget.api.lookupGeoSite(tag, offset: offset),
            onTag: (tag) {
              if (mounted) _input.text = tag;
            },
          ),
          dismissible: true,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = _geoError(error, strings.queryFailedCheckDatabaseOrTry),
        );
      }
    } finally {
      if (mounted) setState(() => _looking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context), type = Theme.of(context).textTheme;
    final enabled = widget.enabled && !_looking;
    final field = TextFormField(
      key: ValueKey(_ip ? 'geo-lookup-target' : 'geosite-lookup-tag'),
      controller: _input,
      readOnly: _looking,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.search,
      onFieldSubmitted: (_) => _lookup(),
      validator: (value) => _ip
          ? (validGeoLookupTarget(value ?? '')
                ? null
                : strings.enterDomainNameOrIpWithout)
          : (validGeoSiteTag(value ?? '')
                ? null
                : strings.enterValidGeositeTag),
      decoration: InputDecoration(
        hintText: _ip ? strings.domainNameOrIp : strings.enterGeositeTag,
        errorMaxLines: 2,
      ),
    );
    final resolver = _ip
        ? AckwrapSelect<String>(
            fieldKey: const ValueKey('geo-lookup-dns'),
            label: strings.dnsParsing,
            showLabel: false,
            value: _dns,
            items: [
              for (final value in geoLookupResolvers)
                DropdownMenuItem(
                  value: value,
                  child: Text(value, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _looking
                ? null
                : (value) {
                    if (value != null) setState(() => _dns = value);
                  },
          )
        : null;
    final button = AckwrapActionButton(
      key: ValueKey(_ip ? 'geo-lookup-submit' : 'geosite-lookup-submit'),
      label: _looking ? strings.query : strings.query2,
      icon: Icons.search,
      onPressed: enabled ? _lookup : null,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Text(
              _ip ? strings.geoipQuery : strings.geositeQuery,
              style: type.titleSmall,
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context);
                final inline =
                    MediaQuery.sizeOf(context).width >= 640 &&
                    constraints.maxWidth >= scale.scale(_ip ? 315 : 180);
                return inline
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Expanded(child: field),
                          if (resolver != null)
                            SizedBox(width: scale.scale(160), child: resolver),
                          button,
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [field, ?resolver, button],
                      );
              },
            ),
            if (!widget.asset.available)
              Text(
                strings.databaseFileDoesNotExistClick,
                style: type.bodySmall?.copyWith(color: t.tertiary),
              ),
            if (_error case final error?)
              AckwrapNotice(message: error, isError: true),
          ],
        ),
      ),
    );
  }
}

class _GeoLookupDialog extends StatelessWidget {
  const _GeoLookupDialog({required this.result});
  final GeoLookup result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme, t = AckwrapTokens.of(context);
    Widget fact(String label, String value) => _GeoBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(label, style: theme.labelSmall?.copyWith(color: t.tertiary)),
          Text(value, style: theme.titleSmall),
        ],
      ),
    );
    Widget match(String title, List<String> values, {bool ip = false}) =>
        _GeoBox(
          padding: 17,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Row(
                spacing: 8,
                children: [
                  Expanded(child: Text(title, style: theme.titleSmall)),
                  Text(
                    strings.articles(values.length.toString()),
                    style: theme.labelSmall,
                  ),
                ],
              ),
              if (values.isEmpty)
                Text(strings.noMatchesYet)
              else if (ip)
                for (final value in values)
                  SizedBox(
                    width: double.infinity,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: t.glass ? t.panelInset(context) : t.card,
                        borderRadius: BorderRadius.circular(t.radiusMedium),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Text(
                          value,
                          style: theme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                    ),
                  )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final value in values) _GeoPill(value)],
                ),
            ],
          ),
        );
    return AckwrapDialog(
      panelKey: const ValueKey('geo-lookup-dialog'),
      title: Text(strings.geoQueryResults(result.target.toString())),
      size: AckwrapDialogSize.large,
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          AckwrapFormColumns(
            columns: 3,
            children: [
              fact(strings.queryTarget, result.target),
              fact(
                strings.targetType,
                result.isDomain ? strings.domainName : strings.ipAddress,
              ),
              fact(
                strings.dnsParsing,
                result.isDomain ? result.dnsServer : strings.noNeedToParse,
              ),
            ],
          ),
          if (result.isDomain)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text(strings.parsingAddresses, style: theme.titleSmall),
                if (result.resolvedIps.isEmpty)
                  Text(strings.notParsedToIpAddress)
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final ip in result.resolvedIps) _GeoPill(ip),
                    ],
                  ),
              ],
            ),
          AckwrapFormColumns(
            columns: result.isDomain ? 2 : 1,
            children: [
              match(strings.geoipHit, result.geoIpMatches, ip: true),
              if (result.isDomain)
                match(strings.geositeHit, result.geoSiteMatches),
            ],
          ),
          Text(strings.databaseStatus, style: theme.titleSmall),
          AckwrapFormColumns(
            columns: 2,
            children: [
              for (final asset in result.assets)
                _GeoBox(
                  child: Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(asset.name, style: theme.titleSmall),
                            Text(
                              _formatTime(context, asset.updatedAt),
                              style: theme.labelSmall?.copyWith(
                                color: t.tertiary,
                              ),
                            ),
                            if (asset.hasError)
                              Text(
                                strings.lastUpdateFailed,
                                style: TextStyle(color: t.error),
                              ),
                          ],
                        ),
                      ),
                      AckwrapStatusPill(
                        label: asset.ready
                            ? strings.available2
                            : strings.notReady,
                        highlight: asset.ready,
                        isError: !asset.ready,
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (result.notice case final notice?) AckwrapNotice(message: notice),
        ],
      ),
    );
  }

  static String _formatTime(BuildContext context, DateTime? date) {
    if (date == null) return strings.notUpdated;
    final format = MaterialLocalizations.of(context);
    return '${format.formatCompactDate(date)} ${format.formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}';
  }
}

class _GeoSiteDialog extends StatefulWidget {
  const _GeoSiteDialog({
    required this.initial,
    required this.read,
    required this.onTag,
  });
  final GeoSitePage initial;
  final Future<GeoSitePage> Function(String tag, int offset) read;
  final ValueChanged<String> onTag;

  @override
  State<_GeoSiteDialog> createState() => _GeoSiteDialogState();
}

class _GeoSiteDialogState extends State<_GeoSiteDialog> {
  late var _page = widget.initial;
  final _scroll = ScrollController();
  bool _reading = false;
  String? _error;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _read(String tag, int offset) async {
    if (_reading) return;
    setState(() {
      _reading = true;
      _error = null;
    });
    try {
      final result = await widget.read(tag, offset);
      if (!mounted) return;
      setState(() => _page = result);
      if (_scroll.hasClients) _scroll.jumpTo(0);
      widget.onTag(result.tag);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = _geoError(error, strings.readGeoSitePageFailed),
        );
      }
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final first = _page.offset + 1, last = _page.offset + _page.items.length;
    return AckwrapDialog(
      panelKey: const ValueKey('geosite-lookup-dialog'),
      title: Text(strings.total2(_page.tag.toString(), _page.total.toString())),
      size: AckwrapDialogSize.large,
      focusClose: true,
      reserveScrollbarSpace: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (_error case final error?)
            AckwrapNotice(message: error, isError: true),
          if (_page.notice case final notice?) AckwrapNotice(message: notice),
          if (_reading)
            LinearProgressIndicator(semanticsLabel: strings.readingGeosite),
          if (_page.suggestions.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final tag in _page.suggestions)
                  AckwrapActionButton(
                    label: tag,
                    size: AckwrapButtonSize.row,
                    onPressed: _reading ? null : () => _read(tag, 0),
                  ),
              ],
            ),
          if (_page.items.isNotEmpty) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: t.border),
                borderRadius: BorderRadius.circular(t.radiusLarge),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .55,
                ),
                child: ListView.separated(
                  controller: _scroll,
                  primary: false,
                  shrinkWrap: true,
                  itemCount: _page.items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = _page.items[index];
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '${item.type}  ',
                              style: TextStyle(color: t.tertiary),
                            ),
                            TextSpan(text: item.value),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            Text('$first–$last / ${_page.total}'),
          ],
        ],
      ),
      actions: [
        AckwrapActionButton(
          label: strings.previousPage,
          onPressed: _reading || _page.offset == 0
              ? null
              : () => _read(
                  _page.tag,
                  (_page.offset - _page.limit).clamp(0, _page.offset),
                ),
        ),
        AckwrapActionButton(
          label: strings.nextPage,
          onPressed: _reading || _page.offset + _page.limit >= _page.total
              ? null
              : () => _read(_page.tag, _page.offset + _page.limit),
        ),
      ],
    );
  }
}
