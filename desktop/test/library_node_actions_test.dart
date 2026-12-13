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
      const NodeSelection.uids([first, second]),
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
    await expectLater(
      api.delete(const NodeSelection.uids([first, first])),
      throwsFormatException,
    );
    await expectLater(
      api.delete(const NodeSelection.uids(['not a node ID'])),
      throwsFormatException,
    );
    expect(payloads, hasLength(2));
  });

  test('row ids keep by-line rename ordered across subscriptions', () async {
    final api = LibraryNodeActions((method, path, {body, query}) async {
      expect(body, {
        'ids': [12, 11],
        'mode': 'lines',
        'names': ['Beta', 'Alpha'],
      });
      return {'success': 2, 'failed': 0};
    });
    expect(
      await api.rename(
        const NodeSelection.ids([12, 11]),
        NodeRenameMode.lines,
        text: 'Beta\nAlpha',
      ),
      (success: 2, failed: 0),
    );
    await expectLater(
      api.delete(const NodeSelection.ids([11, 11])),
      throwsFormatException,
    );
  });
}
