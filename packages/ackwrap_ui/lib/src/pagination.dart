import 'package:material_ui/material_ui.dart';

import 'field.dart';
import 'theme.dart';
import 'tokens.dart';

typedef AckwrapPaginationLabels = ({
  String rowsPerPage,
  String previousPage,
  String nextPage,
  String Function(int first, int last, int total) range,
  String Function(int page, int pages) page,
});

/// Pagination controls only; the caller owns queries, loading and readback.
class AckwrapPagination extends StatelessWidget {
  const AckwrapPagination({
    super.key,
    required this.offset,
    required this.pageSize,
    required this.total,
    required this.onOffsetChanged,
    required this.onPageSizeChanged,
    this.pageSizeKey,
    this.pageSizes = const [10, 25, 50, 100],
    this.webSpacing = false,
    this.labels,
  }) : assert(offset >= 0),
       assert(pageSize > 0),
       assert(total >= 0);

  final int offset, pageSize, total;
  final ValueChanged<int>? onOffsetChanged, onPageSizeChanged;
  final Key? pageSizeKey;
  final List<int> pageSizes;
  final bool webSpacing;
  final AckwrapPaginationLabels? labels;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final last = (offset + pageSize).clamp(0, total);
    final pages = (total + pageSize - 1) ~/ pageSize;
    final first = total == 0 ? 0 : offset + 1;
    final page = offset ~/ pageSize + 1;
    final pageCount = pages == 0 ? 1 : pages;
    final material = MaterialLocalizations.of(context);
    final base = ackwrapButtonStyle(
      context,
      size: webSpacing ? AckwrapButtonSize.table : AckwrapButtonSize.action,
    );
    final buttonStyle = webSpacing
        ? base.copyWith(
            minimumSize: WidgetStatePropertyAll(Size(58, t.controlHeight(32))),
          )
        : base;
    Widget turnPage(String caption, VoidCallback? action) => Tooltip(
      message: caption,
      excludeFromSemantics: true,
      child: OutlinedButton(
        style: buttonStyle,
        onPressed: action,
        child: Text(caption),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: t.border),
        borderRadius: BorderRadius.circular(
          webSpacing ? t.radiusMedium : t.radiusSmall,
        ),
      ),
      child: Padding(
        padding: EdgeInsets.all(webSpacing ? 13 : 8),
        child: OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.start,
          spacing: 12,
          overflowSpacing: 8,
          children: [
            Text(
              labels?.range(first, last, total) ??
                  material.pageRowsInfoTitle(first, last, total, false),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: MediaQuery.textScalerOf(context).scale(
                    webSpacing
                        ? 80
                        : t.compact
                        ? 60
                        : 68,
                  ),
                  child: AckwrapSelect<int>(
                    fieldKey: pageSizeKey,
                    label: labels?.rowsPerPage ?? material.rowsPerPageTitle,
                    showLabel: false,
                    contentPadding: webSpacing
                        ? const EdgeInsetsDirectional.fromSTEB(14, 5, 4, 5)
                        : null,
                    value: pageSize,
                    items: [
                      for (final size in {...pageSizes, pageSize})
                        DropdownMenuItem(value: size, child: Text('$size')),
                    ],
                    onChanged: onPageSizeChanged == null
                        ? null
                        : (size) {
                            if (size != null && size != pageSize) {
                              onPageSizeChanged!(size);
                            }
                          },
                  ),
                ),
                turnPage(
                  labels?.previousPage ?? material.previousPageTooltip,
                  onOffsetChanged == null || offset == 0
                      ? null
                      : () => onOffsetChanged!(
                          (offset - pageSize).clamp(0, offset),
                        ),
                ),
                Text(
                  labels?.page(page, pageCount) ??
                      '${material.formatDecimal(page)} / ${material.formatDecimal(pageCount)}',
                ),
                turnPage(
                  labels?.nextPage ?? material.nextPageTooltip,
                  onOffsetChanged == null || offset + pageSize >= total
                      ? null
                      : () => onOffsetChanged!(offset + pageSize),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
