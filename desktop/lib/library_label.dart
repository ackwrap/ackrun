final _controlCharacters = RegExp(r'[\x00-\x1f\x7f-\x9f]');
bool hasLibraryControlCharacters(String value) =>
    _controlCharacters.hasMatch(value);
final _connectionLabel = RegExp(
  r'://|@|::|(?:[a-f0-9]{1,4}:){2,}|(?:\d{1,3}\.){3}\d{1,3}'
  r'|\b(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]*\b|\b[a-z0-9-]+:\d+\b|\blocalhost\b'
  r'|\b(?:Bearer|Basic)\s+\S+'
  r'''\b(?:access[_-]?token|(?:ackwrap[_-]?)?api[_-]?(?:token|key)|token|'''
  r'''password|passwd|secret|private[_-]?key|psk|uuid)["']?\s*[=:]''',
  caseSensitive: false,
);

// Parser-generated names can themselves be addresses, credential fragments or
// links. Keep display metadata separate from the connection payload.
String libraryDisplayLabel(String value, String fallback) {
  final label = value.trim();
  return label.isEmpty ||
          label.length > 256 ||
          label.startsWith('{') ||
          _controlCharacters.hasMatch(label) ||
          _connectionLabel.hasMatch(label)
      ? fallback
      : label;
}
