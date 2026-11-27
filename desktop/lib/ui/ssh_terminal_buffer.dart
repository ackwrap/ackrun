part of 'ssh_session_view.dart';

class _SshTerminal extends Terminal {
  _SshTerminal()
    : super(maxLines: 5000, mouseHandler: const _SshTerminalMouseHandler());

  @override
  void eraseScrollbackOnly() {
    // xterm 4.0.0's trimStart leaves surviving BufferLine anchor indices
    // unchanged. Move the viewport lines so selection still uses screen rows.
    buffer.lines.remove(0, buffer.scrollBack);
  }

  bool get canClearScreen =>
      !isUsingAltBuffer &&
      !originMode &&
      buffer.marginTop == 0 &&
      buffer.marginBottom == viewHeight - 1;

  void clearScreen() {
    if (!canClearScreen) return;
    final screen = buffer;
    final cursor = screen.absoluteCursorY;
    final lines = screen.lines;
    var first = cursor;
    var last = cursor;
    // Carry the visible wrapped line, including any part after the cursor.
    while (first > screen.scrollBack && lines[first].isWrapped) {
      first--;
    }
    while (last + 1 < screen.height && lines[last + 1].isWrapped) {
      last++;
    }
    final current = [for (var row = first; row <= last; row++) lines[row]];
    screen.clear();
    current.first.isWrapped = false;
    for (var row = 0; row < current.length; row++) {
      lines[row] = current[row];
    }
    // Keep the column and pending wrap state in the terminal's own cursor.
    screen.setCursorY(cursor - first);
    notifyListeners();
  }
}
