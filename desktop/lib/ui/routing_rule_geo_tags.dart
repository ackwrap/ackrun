part of 'routing_page.dart';

class _GeoTagSearch extends StatefulWidget {
  const _GeoTagSearch({
    super.key,
    required this.api,
    required this.type,
    required this.enabled,
    required this.onAdd,
  });

  final RoutingApi api;
  final ManualRouteType type;
  final bool enabled;
  final ValueChanged<String> onAdd;

  @override
  State<_GeoTagSearch> createState() => _GeoTagSearchState();
}

class _GeoTagSearchState extends State<_GeoTagSearch> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  Timer? _timer;
  List<String> _tags = const [];
  String? _notice, _error;
  int _request = 0;
  bool _loading = false;

  bool get _site => widget.type == ManualRouteType.geoSite;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(_GeoTagSearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) {
      _timer?.cancel();
      _request++;
      _loading = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (_focus.hasFocus && widget.enabled) _search(immediate: true);
  }

  void _search({bool immediate = false}) {
    if (!widget.enabled) return;
    _timer?.cancel();
    final revision = ++_request;
    final query = _text.text.trim();
    final valid = validGeoTagQuery(query);
    setState(() {
      _loading = valid;
      _tags = const [];
      _error = valid ? null : '请输入分类名称，不含 URL 或路径。';
      _notice = null;
    });
    if (!valid) return;
    if (immediate) {
      unawaited(_load(query, revision));
    } else {
      _timer = Timer(const Duration(milliseconds: 200), () {
        unawaited(_load(query, revision));
      });
    }
  }

  Future<void> _load(String query, int revision) async {
    if (!mounted || !widget.enabled || revision != _request) return;
    try {
      final result = await widget.api.searchGeoRuleTags(widget.type, query);
      if (!mounted || revision != _request) return;
      setState(() {
        _tags = result.tags;
        _notice = result.notice;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || revision != _request) return;
      setState(() {
        _error = _geoError(error, '标签加载失败，请重新搜索或手动添加。');
        _loading = false;
      });
    }
  }

  void _add(String value) {
    if (!widget.enabled) return;
    final tag = value.trim();
    if (tag.isEmpty) return;
    if (!validGeoRuleTag(widget.type, tag)) {
      setState(
        () => _error = _site ? '请输入有效的 GeoSite 分类。' : '请输入有效的 GeoIP 区域代码。',
      );
      return;
    }
    _timer?.cancel();
    _request++;
    _text.clear();
    setState(() {
      _error = null;
      _loading = false;
    });
    widget.onAdd(tag);
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context).textTheme;
    final title = _site ? '搜索并添加 GeoSite 分类' : '搜索并添加 GeoIP 区域';
    final input = AckwrapField(
      label: title,
      showLabel: false,
      child: TextField(
        key: const ValueKey('routing-geo-tag-search'),
        controller: _text,
        focusNode: _focus,
        enabled: widget.enabled,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        textInputAction: TextInputAction.done,
        onChanged: (_) => _search(),
        onEditingComplete: () {},
        onSubmitted: _add,
        decoration: InputDecoration(
          hintText: _site ? '例如 geolocation-!cn' : '例如 cn',
        ),
      ),
    );
    final add = AckwrapActionButton(
      key: const ValueKey('routing-geo-tag-add'),
      label: '添加',
      icon: Icons.add,
      onPressed: widget.enabled && _text.text.trim().isNotEmpty
          ? () => _add(_text.text)
          : null,
    );
    return _GeoBox(
      padding: 12,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Text(
            title,
            style: theme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final inline =
                  MediaQuery.sizeOf(context).width >= 640 &&
                  constraints.maxWidth >=
                      MediaQuery.textScalerOf(context).scale(190);
              return inline
                  ? Row(
                      spacing: 8,
                      children: [
                        Expanded(child: input),
                        add,
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [input, add],
                    );
            },
          ),
          if (_tags.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 96),
              child: SingleChildScrollView(
                primary: false,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final tag in _tags)
                      OutlinedButton(
                        key: ValueKey('routing-geo-tag:$tag'),
                        style:
                            ackwrapButtonStyle(
                              context,
                              size: AckwrapButtonSize.row,
                            ).copyWith(
                              shape: const WidgetStatePropertyAll(
                                StadiumBorder(),
                              ),
                            ),
                        onPressed: widget.enabled ? () => _add(tag) : null,
                        child: Text(tag),
                      ),
                  ],
                ),
              ),
            ),
          if (_error ?? _notice ?? (_loading ? '正在查找分类…' : null)
              case final message?)
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                style: theme.bodySmall?.copyWith(
                  color: _error == null ? t.tertiary : t.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
