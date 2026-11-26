import 'package:ackwrap_desktop/library_node_actions.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('by-line rename keeps each name paired with its selected UID', () async {
    const first = '0123456789abcdef', second = 'fedcba9876543210';
    final payloads = <Map<String, Object?>?>[];
    final api = LibraryNodeActions((method, path, {body, query}) async {
      expect(method, 'POST');
      expect(path, ['nodes', 'batch-rename']);
      payloads.add(body);
      return {'success': 1, 'failed': 0};
    });
    final result = await api.rename(
      [first, second],
      NodeRenameMode.lines,
      text: 'First fixture\r\nSecond fixture\n',
    );
    expect(result, (success: 2, failed: 0));
    expect(payloads, [
      {
        'uids': [first],
        'mode': 'lines',
        'names': ['First fixture'],
      },
      {
        'uids': [second],
        'mode': 'lines',
        'names': ['Second fixture'],
      },
    ]);
    await expectLater(api.delete([first, first]), throwsFormatException);
    await expectLater(api.delete(['not a node ID']), throwsFormatException);
    expect(payloads, hasLength(2));
  });
}
