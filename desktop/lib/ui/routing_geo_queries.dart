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
        setState(() => _error = _geoError(error, '查询失败，请检查数据库或输入后重试。'));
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
          ? (validGeoLookupTarget(value ?? '') ? null : '请输入域名或 IP，不含 URL 路径。')
          : (validGeoSiteTag(value ?? '') ? null : '请输入有效的 GeoSite tag。'),
      decoration: InputDecoration(
        hintText: _ip ? '域名或 IP' : '输入 GeoSite tag',
        errorMaxLines: 2,
      ),
    );
    final resolver = _ip
        ? AckwrapSelect<String>(
            fieldKey: const ValueKey('geo-lookup-dns'),
            label: 'DNS 解析',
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
      label: _looking ? '查询中…' : '查询',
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
            Text(_ip ? 'GeoIP 查询' : 'GeoSite 查询', style: type.titleSmall),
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
                '数据库文件不存在，请先点击“更新”后查询。',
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
                  Text('${values.length} 条', style: theme.labelSmall),
                ],
              ),
              if (values.isEmpty)
                const Text('暂无匹配结果')
              else if (ip)
                for (final value in values)
                  SizedBox(
                    width: double.infinity,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: t.card,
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
      title: Text('Geo 查询结果 · ${result.target}'),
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
              fact('查询目标', result.target),
              fact('目标类型', result.isDomain ? '域名' : 'IP 地址'),
              fact('DNS 解析', result.isDomain ? result.dnsServer : '无需解析'),
            ],
          ),
          if (result.isDomain)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                Text('解析地址', style: theme.titleSmall),
                if (result.resolvedIps.isEmpty)
                  const Text('未解析到 IP 地址')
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
              match('GeoIP 命中', result.geoIpMatches, ip: true),
              if (result.isDomain) match('GeoSite 命中', result.geoSiteMatches),
            ],
          ),
          Text('数据库状态', style: theme.titleSmall),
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
                                '最近一次更新失败',
                                style: TextStyle(color: t.error),
                              ),
                          ],
                        ),
                      ),
                      AckwrapStatusPill(
                        label: asset.ready ? '可用' : '未就绪',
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
    if (date == null) return '尚未更新';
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
        setState(() => _error = _geoError(error, '无法读取此页 GeoSite 条目，已保留上次结果。'));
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
      title: Text('${_page.tag} · 共 ${_page.total} 条'),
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
            const LinearProgressIndicator(semanticsLabel: '正在读取 GeoSite'),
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
          label: '上一页',
          onPressed: _reading || _page.offset == 0
              ? null
              : () => _read(
                  _page.tag,
                  (_page.offset - _page.limit).clamp(0, _page.offset),
                ),
        ),
        AckwrapActionButton(
          label: '下一页',
          onPressed: _reading || _page.offset + _page.limit >= _page.total
              ? null
              : () => _read(_page.tag, _page.offset + _page.limit),
        ),
      ],
    );
  }
}
