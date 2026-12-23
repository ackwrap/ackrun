import 'package:ackwrap_ui/ackwrap_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../reorder_ids.dart';
import '../l10n/desktop_language.dart';

/// Native grip and drop behavior for the rule and DNS server tables.
class TableRowReorder {
  const TableRowReorder({
    required this.snapshot,
    required this.ids,
    required this.locked,
    required this.onSave,
  });

  final Object snapshot;
  final List<int> ids;
  final Set<int> locked;
  final ValueChanged<List<int>>? onSave;

  bool get enabled => onSave != null;

  List<int>? _order(int from, int to) =>
      enabled ? moveRowIds(ids, locked, from, to) : null;

  List<int>? _keyboard(int id, int delta) {
    final next = ids.indexOf(id) + delta;
    return next < 0 || next >= ids.length ? null : _order(id, ids[next]);
  }

  Widget dropTarget(int id, Widget child) {
    bool isCurrent(_RowDrag drag) =>
        identical(drag.snapshot, snapshot) && drag.active();
    return DragTarget<_RowDrag>(
      onWillAcceptWithDetails: (details) =>
          isCurrent(details.data) && _order(details.data.id, id) != null,
      onAcceptWithDetails: (details) {
        if (!isCurrent(details.data)) return;
        if (_order(details.data.id, id) case final order?) {
          onSave?.call(order);
        }
      },
      builder: (context, candidates, _) => candidates.isEmpty
          ? child
          : DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border.all(color: AckwrapTokens.of(context).accent),
              ),
              child: child,
            ),
    );
  }
}

typedef _RowDrag = ({Object snapshot, int id, bool Function() active});

class TableOrderGrip extends StatefulWidget {
  const TableOrderGrip({
    super.key,
    required this.sort,
    required this.id,
    required this.label,
  });

  final TableRowReorder sort;
  final int id;
  final String label;

  @override
  State<TableOrderGrip> createState() => _TableOrderGripState();
}

class _TableOrderGripState extends State<TableOrderGrip> {
  late final _focus = FocusNode(onKeyEvent: _onKey);
  bool _dragging = false, _cancelled = false;

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape && _dragging) {
      _cancelled = true;
      return KeyEventResult.handled;
    }
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -1,
      LogicalKeyboardKey.arrowDown => 1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    if (widget.sort._keyboard(widget.id, delta) case final next?
        when !_dragging) {
      widget.sort.onSave?.call(next);
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sort = widget.sort;
    final enabled =
        sort._keyboard(widget.id, -1) != null ||
        sort._keyboard(widget.id, 1) != null;
    final handle = AckwrapIconAction(
      label: strings.adjustOrderOfDrawOrArrow(widget.label.toString()),
      icon: Icons.drag_indicator,
      size: AckwrapButtonSize.row,
      focusNode: _focus,
      onPressed: enabled ? _focus.requestFocus : null,
    );
    final t = AckwrapTokens.of(context);
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.grab : MouseCursor.defer,
      child: Draggable<_RowDrag>(
        axis: Axis.vertical,
        affinity: Axis.vertical,
        maxSimultaneousDrags: enabled ? 1 : 0,
        allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
        data: (
          snapshot: sort.snapshot,
          id: widget.id,
          active: () => mounted && !_cancelled,
        ),
        onDragStarted: () {
          _dragging = true;
          _cancelled = false;
          _focus.requestFocus();
        },
        onDragEnd: (_) => _dragging = false,
        feedback: Material(
          color: t.elevated,
          elevation: 6,
          borderRadius: BorderRadius.circular(t.radiusMedium),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ),
        childWhenDragging: Opacity(opacity: .5, child: handle),
        child: handle,
      ),
    );
  }
}

class TableOrderLock extends StatelessWidget {
  const TableOrderLock(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = AckwrapTokens.of(context);
    return Tooltip(
      message: label,
      child: Container(
        width: t.controlHeight(28),
        height: t.controlHeight(28),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: t.line),
        ),
        child: Icon(Icons.lock_outline, size: 13, color: t.tertiary),
      ),
    );
  }
}
