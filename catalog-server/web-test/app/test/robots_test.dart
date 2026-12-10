import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/models.dart';
import 'package:web_test_app/screens/robots.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const local = EndpointInfo(
  name: 'local',
  address: 'http://127.0.0.1:8480',
  kind: 'local',
);

const recorded = {
  'found': [
    {
      'bucket': 'novarc-data-us-west-2-novai-test',
      'robot_id': 'NovAI-1113',
      'report_outcome': 'ok',
      'snapshot_at': '2026-12-09T17:43:13Z',
      'last_checked': '2026-12-09T17:43:22Z',
      'bundles': [
        {
          'package': 'novarc-bundle-tigmig-7',
          'version': '7.0.2',
          'in_catalog': true,
          'record': {'bundle': 'novarc-bundle-tigmig-7'},
          'components': [
            {
              'package': 'novarc-ai-nn',
              'pinned_version': '5.1.0',
              'extends': null,
              'installed': true,
            },
          ],
        },
      ],
      'other_packages': [
        {
          'name': 'novarc-luna',
          'reported_name': 'luna',
          'version': '1.5.1.20456',
          'is_novarc': true,
        },
      ],
    },
    {
      'bucket': 'b',
      'robot_id': 'SWR-1',
      'report_outcome': 'malformed',
      'snapshot_at': null,
      'last_checked': '2026-12-09T17:43:22Z',
      'bundles': [],
      'other_packages': [],
    },
  ],
  'not_found': [
    {'robot_id': 'SWR-8101'},
    {'bucket': 'x', 'robot_id': 'Y-2'},
  ],
};

Future<List<http.Request>> pumpScreen(
  WidgetTester tester,
  http.Response Function(http.Request) reply,
) async {
  tester.view.physicalSize = const Size(1000, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <http.Request>[];
  final client = MockClient((r) async {
    sent.add(r);
    return reply(r);
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RobotsScreen(client: ApiClient(client, origin), endpoint: local),
      ),
    ),
  );
  return sent;
}

Future<void> submit(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('robots-input')), text);
  await tester.tap(find.byKey(const Key('robots-submit')));
  await tester.pumpAndSettle();
}

void main() {
  group('parseRobots', () {
    test('splits at the first colon and keeps a bare id', () {
      expect(parseRobots('NovAI-1113\nb:SWR-1\n\n  '), [
        {'robot_id': 'NovAI-1113'},
        {'bucket': 'b', 'robot_id': 'SWR-1'},
      ]);
    });

    test('an empty input gives no robots', () {
      expect(parseRobots(''), isEmpty);
    });
  });

  group('robots screen', () {
    testWidgets('shows found robots and not found references', (tester) async {
      final sent = await pumpScreen(
        tester,
        (r) => http.Response(jsonEncode(recorded), 200),
      );
      await submit(tester, 'NovAI-1113\nb:SWR-1');
      expect(sent.single.url.path, '/proxy/robots/batch');
      expect(jsonDecode(sent.single.body), {
        'robots': [
          {'robot_id': 'NovAI-1113'},
          {'bucket': 'b', 'robot_id': 'SWR-1'},
        ],
      });
      expect(find.text('Found (2)'), findsOneWidget);
      expect(
        find.text('novarc-data-us-west-2-novai-test:NovAI-1113'),
        findsOneWidget,
      );
      expect(find.text('report outcome: ok'), findsOneWidget);
      expect(find.text('snapshot: 2026-12-09T17:43:13Z'), findsOneWidget);
      expect(find.text('last checked: 2026-12-09T17:43:22Z'), findsNWidgets(2));
      expect(
        find.text('novarc-bundle-tigmig-7:7.0.2, in_catalog true'),
        findsOneWidget,
      );
      expect(find.text('novarc-ai-nn 5.1.0, installed true'), findsOneWidget);
      expect(
        find.text('novarc-luna 1.5.1.20456, is_novarc true'),
        findsOneWidget,
      );
      expect(find.text('snapshot: none'), findsOneWidget);
      expect(find.text('Not found (2)'), findsOneWidget);
      expect(find.text('SWR-8101'), findsOneWidget);
      expect(find.text('x:Y-2'), findsOneWidget);
    });

    testWidgets('an empty input is sent and the API 400 is shown', (
      tester,
    ) async {
      final sent = await pumpScreen(
        tester,
        (r) => http.Response(
          jsonEncode({'error': 'invalid_input', 'message': 'robots is empty'}),
          400,
        ),
      );
      await submit(tester, '');
      expect(jsonDecode(sent.single.body), {'robots': <Object>[]});
      expect(
        find.text('HTTP 400 invalid_input: robots is empty'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('robots-submit')), findsOneWidget);
    });

    testWidgets('a reply that is not JSON shows the unexpected reply error', (
      tester,
    ) async {
      await pumpScreen(tester, (r) => http.Response('nope', 200));
      await submit(tester, 'a');
      expect(find.byKey(const Key('error')), findsOneWidget);
    });
  });
}
