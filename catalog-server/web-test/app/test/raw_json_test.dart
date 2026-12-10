import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/widgets/raw_json.dart';

void main() {
  test('formatJson indents and keeps the key order as received', () {
    expect(
      formatJson('{"z":1,"a":{"b":[1,2]},"m":null}'),
      '{\n  "z": 1,\n  "a": {\n    "b": [\n      1,\n      2\n    ]\n  },\n  "m": null\n}',
    );
  });

  test('formatJson returns text that is not JSON unchanged', () {
    expect(formatJson('not json'), 'not json');
  });

  testWidgets('the toggle shows and hides the reply', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: RawJson(body: '{"a":1}')),
      ),
    );
    expect(find.byKey(const Key('raw-text')), findsNothing);
    await tester.tap(find.byKey(const Key('raw-toggle')));
    await tester.pump();
    expect(find.text('{\n  "a": 1\n}'), findsOneWidget);
    await tester.tap(find.byKey(const Key('raw-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('raw-text')), findsNothing);
  });
}
