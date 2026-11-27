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

mixin _GeoTagLookup<T extends StatefulWidget> on State<T> {
  Timer? _timer;
  List<String> _tags = const [];
  String? _notice, _error;
  int _request = 0;
  bool _loading = false;

  RoutingApi get _lookupApi;
  ManualRouteType get _lookupType;
  bool get _lookupEnabled;
  String get _lookupFailure;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _cancelLookup() {
    _timer?.cancel();
    _request++;
    _loading = false;
  }

  void _searchGeoTags(String value, {bool immediate = false}) {
    if (!_lookupEnabled) return;
    _timer?.cancel();
    final revision = ++_request;
    final query = value.trim();
    final valid = validGeoTagQuery(query);
    setState(() {
      _loading = valid;
      _tags = const [];
      _error = valid ? null : strings.enterNameOfCategoryWithoutUrl;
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
    if (!mounted || !_lookupEnabled || revision != _request) return;
    try {
      final result = await _lookupApi.searchGeoRuleTags(_lookupType, query);
      if (!mounted || revision != _request) return;
      setState(() {
        _tags = result.tags;
        _notice = result.notice;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || revision != _request) return;
      setState(() {
        _error = _geoError(error, _lookupFailure);
        _loading = false;
      });
    }
  }
}

class _GeoTagSearchState extends State<_GeoTagSearch> with _GeoTagLookup {
  final _text = TextEditingController();
  final _focus = FocusNode();

  bool get _site => widget.type == ManualRouteType.geoSite;
  @override
  RoutingApi get _lookupApi => widget.api;
  @override
  ManualRouteType get _lookupType => widget.type;
  @override
  bool get _lookupEnabled => widget.enabled;
  @override
  String get _lookupFailure => strings.tabLoadingFailedReSearchOr;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (_focus.hasFocus) _searchGeoTags(_text.text, immediate: true);
    });
  }

  @override
  void didUpdateWidget(_GeoTagSearch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) _cancelLookup();
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _add(String value) {
    if (!widget.enabled) return;
    final tag = value.trim();
    if (tag.isEmpty) return;
    if (!validGeoRuleTag(widget.type, tag)) {
      setState(
        () => _error = _site
            ? strings.enterValidGeositeClassification
            : strings.enterValidGeoipAreaCode,
      );
      return;
    }
    _text.clear();
    setState(() {
      _cancelLookup();
      _error = null;
    });
    widget.onAdd(tag);
  }

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final theme = Theme.of(context).textTheme;
    final title = _site
        ? strings.searchAndAddGeositeClass
        : strings.searchAndAddGeoipRange;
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
        onChanged: _searchGeoTags,
        onEditingComplete: () {},
        onSubmitted: _add,
        decoration: InputDecoration(
          hintText: _site ? strings.forExampleGeolocationCn : strings.eGCn,
        ),
      ),
    );
    final add = AckwrapActionButton(
      key: const ValueKey('routing-geo-tag-add'),
      label: strings.add,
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
          if (_error ?? _notice ?? (_loading ? strings.lookingForClasses : null)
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
