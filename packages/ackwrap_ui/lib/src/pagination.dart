import 'package:flutter/material.dart';

import 'field.dart';
import 'theme.dart';
import 'tokens.dart';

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
  }) : assert(offset >= 0),
       assert(pageSize > 0),
       assert(total >= 0);

  final int offset, pageSize, total;
  final ValueChanged<int>? onOffsetChanged, onPageSizeChanged;
  final Key? pageSizeKey;
  final List<int> pageSizes;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    final last = (offset + pageSize).clamp(0, total);
    final pages = (total + pageSize - 1) ~/ pageSize;
    final buttonStyle = ackwrapButtonStyle(
      context,
      size: AckwrapButtonSize.action,
    );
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
        borderRadius: BorderRadius.circular(t.radiusSmall),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: [
            Text('显示 ${total == 0 ? 0 : offset + 1}-$last / 共 $total 条'),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: MediaQuery.textScalerOf(
                    context,
                  ).scale(t.compact ? 60 : 68),
                  child: AckwrapSelect<int>(
                    fieldKey: pageSizeKey,
                    label: '每页条数',
                    showLabel: false,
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
                  '上一页',
                  onOffsetChanged == null || offset == 0
                      ? null
                      : () => onOffsetChanged!(
                          (offset - pageSize).clamp(0, offset),
                        ),
                ),
                Text(
                  '第 ${offset ~/ pageSize + 1} / ${pages == 0 ? 1 : pages} 页',
                ),
                turnPage(
                  '下一页',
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
