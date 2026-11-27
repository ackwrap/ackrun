part of 'ssh_session_view.dart';

class _SshTerminalSelection extends TerminalController {
  _SshTerminalSelection(this.terminal);

  final Terminal terminal;
  Buffer? _selectedBuffer;

  @override
  void setSelection(CellAnchor base, CellAnchor extent, {SelectionMode? mode}) {
    if (mode == null && !base.offset.isEqual(extent.offset)) {
      // xterm 4.0.0 adds one cell based on the column alone during a drag.
      // Recover the hit cell, then include the final cell in reading order.
      if (extent.x > base.x) extent.reposition(extent.x - 1);
      final last = base.offset.isAfter(extent.offset) ? base : extent;
      last.reposition(last.x + 1);
    }
    final buffer = terminal.buffer;
    final range = _SshTextRange.trim(
      buffer,
      BufferRangeLine(base.offset, extent.offset).normalized,
    );
    if (range == null) {
      base.dispose();
      extent.dispose();
      clearSelection();
      return;
    }
    base.reparent(buffer.lines[range.begin.y], range.begin.x);
    extent.reparent(buffer.lines[range.end.y], range.end.x);
    _selectedBuffer = buffer;
    super.setSelection(base, extent, mode: SelectionMode.line);
  }

  @override
  void clearSelection() {
    _selectedBuffer = null;
    super.clearSelection();
  }

  @override
  BufferRange? get selection {
    final range = super.selection;
    final buffer = terminal.buffer;
    if (range == null || !identical(_selectedBuffer, buffer)) return null;
    return _SshTextRange.trim(buffer, range.normalized);
  }

  void selectAll() {
    final buffer = terminal.buffer;
    setSelection(
      buffer.createAnchor(0, 0),
      buffer.createAnchor(buffer.viewWidth, buffer.height - 1),
      mode: SelectionMode.line,
    );
  }
}

/// Paint and copy the same text cells. Keep any line breaks inside the
/// selection, but leave unused columns and trailing empty rows unselected.
class _SshTextRange extends BufferRangeLine {
  _SshTextRange(this.buffer, super.begin, super.end);

  final Buffer buffer;

  static _SshTextRange? trim(Buffer buffer, BufferRange range) {
    if (range.isCollapsed ||
        range.begin.y < 0 ||
        range.end.y >= buffer.height) {
      return null;
    }
    final text = _SshTextRange(buffer, range.begin, range.end);
    for (var first = text.begin.y; first <= text.end.y; first++) {
      final (start, end) = text._columns(first);
      if (start == end) continue;
      for (var last = text.end.y; last >= first; last--) {
        final (lastStart, lastEnd) = text._columns(last);
        if (lastStart < lastEnd) {
          return _SshTextRange(
            buffer,
            CellOffset(start, first),
            CellOffset(lastEnd, last),
          );
        }
      }
    }
    return null;
  }

  (int, int) _columns(int row) {
    final line = buffer.lines[row];
    final width = line.getTrimmedLength().clamp(0, line.length);
    var start = row == begin.y ? begin.x.clamp(0, width) : 0;
    var stop = row == end.y ? end.x.clamp(start, width) : width;
    if (start < stop) {
      // A hit on either half of a double-width character selects it whole.
      if (start > 0 && line.getWidth(start - 1) == 2) start--;
      if (stop < width && line.getWidth(stop - 1) == 2) stop++;
    }
    return (start, stop);
  }

  @override
  Iterable<BufferSegment> toSegments() sync* {
    for (var row = begin.y; row <= end.y; row++) {
      final (start, stop) = _columns(row);
      yield BufferSegment(this, row, start, stop);
    }
  }
}
