part of 'settings_page.dart';

// Keep traversal stable when the cache options are toggled.
enum _ExperimentalTab {
  cache,
  fakeIp,
  dns,
  save;

  Widget wrap(Widget child) => FocusTraversalOrder(
    order: NumericFocusOrder(index.toDouble()),
    child: child,
  );
}

class _ExperimentalCache extends StatelessWidget {
  const _ExperimentalCache({
    required this.cacheEnabled,
    required this.storeFakeIp,
    required this.storeDns,
    required this.onCache,
    required this.onFakeIp,
    required this.onDns,
  });

  final bool cacheEnabled, storeFakeIp, storeDns;
  final ValueChanged<bool>? onCache, onFakeIp, onDns;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final scale = MediaQuery.textScalerOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        LayoutBuilder(
          key: const ValueKey('experimental-cache-header'),
          builder: (context, constraints) {
            // At the narrowest widths WebUI shrinks both sides of this row
            // and wraps the label, rather than moving the checkbox below it.
            final space = constraints.maxWidth - 12;
            final labelWidth = 16 + 8 + scale.scale(72);
            final summaryWidth = 17 + 8 + scale.scale(307);
            final width = math.min(
              labelWidth,
              space * labelWidth / (labelWidth + summaryWidth),
            );
            final shrink = (summaryWidth - (space - width)) / summaryWidth;
            final iconSize = (17 * (1 - shrink)).clamp(10.0, 17.0);
            return Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Row(
                    spacing: 8,
                    children: [
                      Icon(
                        Icons.storage_rounded,
                        size: iconSize,
                        color: t.accent,
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(
                                strings.cacheFile,
                                style: _settingLabel(
                                  context,
                                  large: true,
                                ).copyWith(fontWeight: FontWeight.w500),
                              ),
                            ),
                            Text(
                              strings.cacheFakeipRuleSetAndDns,
                              style: _settingCaption(context),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: t.compact ? width : math.max(48, width),
                  child: _ExperimentalTab.cache.wrap(
                    _ExperimentalCacheCheckbox(
                      key: const ValueKey('experimental-cache-enabled'),
                      label: strings.enableCacheFile,
                      value: cacheEnabled,
                      onChanged: onCache,
                      glyphWidth: width < labelWidth ? 13 : 16,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        if (cacheEnabled)
          AckwrapFormColumns(
            columns: 2,
            children: [
              _ExperimentalTab.fakeIp.wrap(
                _ExperimentalCacheCheckbox(
                  key: const ValueKey('experimental-fake-ip'),
                  label: strings.fakeipCache,
                  caption: strings.keepsAllocatedFakeipMapAfterRestart,
                  value: storeFakeIp,
                  onChanged: onFakeIp,
                ),
              ),
              _ExperimentalTab.dns.wrap(
                _ExperimentalCacheCheckbox(
                  key: const ValueKey('experimental-dns-cache'),
                  label: strings.lastingCompleteDnsCache,
                  caption: strings.continueToReuseFullDnsQuery,
                  value: storeDns,
                  onChanged: onDns,
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// Use a single tab stop and hit target for each checkbox and its label.
class _ExperimentalCacheCheckbox extends StatefulWidget {
  const _ExperimentalCacheCheckbox({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.caption,
    this.glyphWidth = 16,
  });

  final String label;
  final String? caption;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final double glyphWidth;

  @override
  State<_ExperimentalCacheCheckbox> createState() =>
      _ExperimentalCacheCheckboxState();
}

class _ExperimentalCacheCheckboxState
    extends State<_ExperimentalCacheCheckbox> {
  var _focused = false;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final caption = widget.caption;
    final outlined = caption != null;
    final onChanged = widget.onChanged;
    final enabled = onChanged != null;
    final VoidCallback? onTap = enabled ? () => onChanged(!widget.value) : null;
    // These are the intrinsic Chrome form colors (not card/theme fills).
    final systemFill = t.dark ? const Color(0xff3b3b3b) : Colors.white;
    final systemBorder = t.dark
        ? const Color(0xff858585)
        : const Color(0xff767676);
    final glyph = SizedBox(
      width: widget.glyphWidth,
      height: 16,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          if (_focused && enabled)
            Positioned.fill(
              left: -3,
              right: -3,
              top: -3,
              bottom: -3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: t.text, width: 1.5),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          IgnorePointer(
            child: ExcludeFocus(
              child: Transform.scale(
                scaleX: widget.glyphWidth / Checkbox.width,
                scaleY: 16 / Checkbox.width,
                child: Checkbox(
                  value: widget.value,
                  onChanged: onChanged == null ? null : (_) {},
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(2),
                  ),
                  side: BorderSide(color: systemBorder),
                  checkColor: systemFill,
                  fillColor: WidgetStateProperty.resolveWith(
                    (states) => !enabled
                        ? t.buttonHover
                        : widget.value
                        ? t.accent
                        : systemFill,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    final title = Text(
      widget.label,
      style: _settingLabel(context).copyWith(
        color: enabled ? t.text : t.disabled,
        fontWeight: outlined ? FontWeight.w500 : FontWeight.w400,
      ),
    );
    final content = Row(
      spacing: outlined ? 12 : 8,
      crossAxisAlignment: outlined
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        if (outlined)
          Padding(padding: const EdgeInsets.only(top: 2), child: glyph)
        else
          glyph,
        Flexible(
          child: caption == null
              ? title
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    title,
                    Text(caption, style: _settingCaption(context)),
                  ],
                ),
        ),
      ],
    );
    return Semantics(
      label: caption == null ? widget.label : '${widget.label}\n$caption',
      checked: widget.value,
      enabled: enabled,
      focusable: enabled,
      focused: _focused && enabled,
      onTap: onTap,
      child: InkWell(
        excludeFromSemantics: true,
        splashFactory: NoSplash.splashFactory,
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        onFocusChange: (focused) => setState(() => _focused = focused),
        onTap: onTap,
        child: ExcludeSemantics(
          child: Container(
            constraints: BoxConstraints(minHeight: t.controlHeight(16)),
            alignment: AlignmentDirectional.centerStart,
            decoration: outlined
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(t.radiusMedium),
                    border: Border.all(color: t.border),
                  )
                : null,
            padding: outlined ? const EdgeInsets.all(12) : null,
            child: content,
          ),
        ),
      ),
    );
  }
}
