import 'package:ackwrap_desktop/ui/window_title_bar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('ackwrap/window');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('runner advertises its custom caption with a native fallback', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw MissingPluginException();
    });
    expect(await enableCustomWindowsCaption(), isFalse);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'enableCustomCaption');
      return true;
    });
    expect(await enableCustomWindowsCaption(), isTrue);
  });

  testWidgets(
    'Windows-ordered caption remains usable above the modal barrier',
    (tester) async {
      final commands = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        commands.add(call.method);
        return null;
      });
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => DesktopFramedContent(child: child!),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const AlertDialog(content: Text('Fixture')),
                ),
                child: const Text('Open dialog'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open dialog'));
      await tester.pumpAndSettle();
      expect(find.text('Fixture'), findsOneWidget);
      final width = tester.getSize(find.byType(DesktopFramedContent)).width;
      for (final (label, inset) in [
        ('最小化', 66.0),
        ('最大化 / 还原', 42.0),
        ('关闭窗口', 18.0),
      ]) {
        expect(
          tester.getCenter(find.bySemanticsLabel(label)),
          Offset(width - inset, 17),
        );
      }
      for (final label in ['最小化', '最大化 / 还原', '关闭窗口']) {
        await tester.tap(find.bySemanticsLabel(label));
        await tester.pump();
      }
      expect(commands, ['minimize', 'toggleMaximize', 'close']);
    },
  );
}
