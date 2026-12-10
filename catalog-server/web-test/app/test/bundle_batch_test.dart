import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/models.dart';
import 'package:web_test_app/screens/bundle_batch.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const local = EndpointInfo(
  name: 'local',
  address: 'http://127.0.0.1:8480',
  kind: 'local',
);

Future<List<http.Request>> pumpScreen(
  WidgetTester tester,
  http.Response Function(http.Request) reply,
) async {
  final sent = <http.Request>[];
  final client = MockClient((r) async {
    sent.add(r);
    return reply(r);
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: BundleBatchScreen(
          client: ApiClient(client, origin),
          endpoint: local,
        ),
      ),
    ),
  );
  return sent;
}

Future<void> submit(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('batch-input')), text);
  await tester.ensureVisible(find.byKey(const Key('batch-submit')));
  await tester.tap(find.byKey(const Key('batch-submit')));
  await tester.pumpAndSettle();
}

void main() {
  group('parsePairs', () {
    test('adds the prefix only when missing and splits at the first colon', () {
      expect(parsePairs('luna-7:7.0.2\nnovarc-bundle-tig:1:2'), [
        {'bundle': 'novarc-bundle-luna-7', 'version': '7.0.2'},
        {'bundle': 'novarc-bundle-tig', 'version': '1:2'},
      ]);
    });

    test('skips blank lines and keeps a line without a colon', () {
      expect(parsePairs('\n  \nluna\n'), [
        {'bundle': 'novarc-bundle-luna', 'version': ''},
      ]);
    });

    test('an empty input gives no pairs', () {
      expect(parsePairs(''), isEmpty);
    });
  });

  group('bundle batch screen', () {
    testWidgets('shows found records and not found pairs', (tester) async {
      final sent = await pumpScreen(
        tester,
        (r) => http.Response(
          jsonEncode({
            'found': [
              {
                'bundle': 'novarc-bundle-luna-7',
                'version': '7.0.2',
                'stage': 'staging',
                'released': false,
                'components': [
                  {'package': 'novarc-ai-nn', 'pinned_version': '5.1.0'},
                ],
              },
            ],
            'not_found': [
              {'bundle': 'novarc-bundle-nope', 'version': '1.0.0'},
            ],
          }),
          200,
        ),
      );
      await submit(tester, 'luna-7:7.0.2\nnope:1.0.0');
      expect(sent.first.url.path, '/proxy/bundle-versions/batch');
      expect(sent.first.headers['content-type'], contains('application/json'));
      expect(jsonDecode(sent.first.body), {
        'pairs': [
          {'bundle': 'novarc-bundle-luna-7', 'version': '7.0.2'},
          {'bundle': 'novarc-bundle-nope', 'version': '1.0.0'},
        ],
      });
      expect(find.text('Found (1)'), findsOneWidget);
      expect(find.text('novarc-bundle-luna-7:7.0.2'), findsOneWidget);
      expect(find.textContaining('novarc-ai-nn 5.1.0'), findsOneWidget);
      expect(find.text('Not found (1)'), findsOneWidget);
      expect(find.text('novarc-bundle-nope:1.0.0'), findsOneWidget);
    });

    testWidgets('several found records and several not found pairs render', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        (r) => http.Response(
          jsonEncode({
            'found': [
              for (final v in ['1.0.0', '1.0.1'])
                {'bundle': 'novarc-bundle-a', 'version': v, 'components': []},
            ],
            'not_found': [
              for (final v in ['2.0.0', '2.0.1'])
                {'bundle': 'novarc-bundle-b', 'version': v},
            ],
          }),
          200,
        ),
      );
      await submit(tester, 'a:1.0.0');
      expect(find.text('Found (2)'), findsOneWidget);
      expect(find.text('Not found (2)'), findsOneWidget);
      expect(find.text('novarc-bundle-b:2.0.1'), findsOneWidget);
    });

    testWidgets('an empty input is sent and the API 400 is shown', (
      tester,
    ) async {
      final sent = await pumpScreen(
        tester,
        (r) => http.Response(
          jsonEncode({'error': 'invalid_input', 'message': 'pairs is empty'}),
          400,
        ),
      );
      await submit(tester, '');
      expect(jsonDecode(sent.first.body), {'pairs': <Object>[]});
      expect(
        find.text('HTTP 400 invalid_input: pairs is empty'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('batch-input')), findsOneWidget);
    });

    testWidgets('more than 200 pairs are sent and the API 400 is shown', (
      tester,
    ) async {
      final sent = await pumpScreen(
        tester,
        (r) => http.Response(
          jsonEncode({'error': 'invalid_input', 'message': 'too many pairs'}),
          400,
        ),
      );
      final lines = [for (var i = 0; i < 201; i++) 'b$i:1.0.$i'].join('\n');
      await submit(tester, lines);
      expect((jsonDecode(sent.first.body)['pairs'] as List).length, 201);
      expect(
        find.text('HTTP 400 invalid_input: too many pairs'),
        findsOneWidget,
      );
    });

    testWidgets('an unreachable API leaves the form usable', (tester) async {
      await pumpScreen(
        tester,
        (r) => http.Response(
          jsonEncode({'error': 'api_unreachable', 'message': 'x'}),
          502,
        ),
      );
      await submit(tester, 'luna:1');
      expect(find.byKey(const Key('error')), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('batch-submit')))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('a reply that is not JSON shows the unexpected reply error', (
      tester,
    ) async {
      await pumpScreen(tester, (r) => http.Response('not json', 200));
      await submit(tester, 'luna:1');
      expect(
        find.text('HTTP : The reply was not the expected JSON.'),
        findsNothing,
      );
      expect(find.byKey(const Key('error')), findsOneWidget);
    });
  });
}
