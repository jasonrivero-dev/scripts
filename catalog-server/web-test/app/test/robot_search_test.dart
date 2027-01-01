import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/models.dart';
import 'package:web_test_app/screens/robot_search.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const local = EndpointInfo(
  name: 'local',
  address: 'https://localhost',
  kind: 'local',
);

Map<String, dynamic> bodyOf(http.Request r) =>
    jsonDecode(r.body) as Map<String, dynamic>;

Map<String, Object?> robot(int i) => {
  'bucket': 'synthetic-mock',
  'robot_id': i.isEven ? 'SWR-$i' : 'NovAI-$i',
  'package': 'novarc-bundle-3rd',
  'version': '1.1.0',
  'in_catalog': true,
  'released': true,
  'stage': 'prod',
  'snapshot_at': '2026-12-01T10:00:00Z',
  'last_checked': '2026-12-02T10:00:00Z',
};

http.Response pageReply(http.Request r, int total) {
  final page = bodyOf(r)['page'] as int;
  final perPage = bodyOf(r)['per_page'] as int? ?? 50;
  final start = (page - 1) * perPage;
  final count = (total - start).clamp(0, perPage);
  return http.Response(
    jsonEncode({
      'page': page,
      'per_page': perPage,
      'total': total,
      'items': [for (var i = 0; i < count; i++) robot(start + i)],
    }),
    200,
  );
}

late ApiClient api;

Future<List<http.Request>> pumpScreen(
  WidgetTester tester,
  http.Response Function(http.Request) reply,
) async {
  tester.view.physicalSize = const Size(1000, 30000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <http.Request>[];
  api = ApiClient(
    MockClient((r) async {
      sent.add(r);
      return reply(r);
    }),
    origin,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RobotSearchScreen(client: api, endpoint: local),
      ),
    ),
  );
  return sent;
}

Future<void> type(WidgetTester tester, String key, String text) =>
    tester.enterText(find.byKey(Key(key)), text);

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

bool enabled(WidgetTester tester, String key) =>
    tester.widget<OutlinedButton>(find.byKey(Key(key))).onPressed != null;

void main() {
  testWidgets('every filled filter is sent with its type', (tester) async {
    final sent = await pumpScreen(tester, (r) => pageReply(r, 3));
    await type(tester, 'search-bundle', 'novarc-bundle-3rd');
    await type(tester, 'search-version', '1.1.0');
    await type(tester, 'search-stage', 'prod');
    await type(tester, 'search-per-page', '2');
    await type(tester, 'search-buckets', 'bucket-a\n\n bucket-b \n');
    await type(tester, 'search-robots', 'bucket-a:R-1\nbucket-b:R-2');
    await tapKey(tester, 'search-submit');
    expect(sent.single.method, 'POST');
    expect(sent.single.url.path, '/proxy/robots/search');
    expect(bodyOf(sent.single), {
      'bundle': 'novarc-bundle-3rd',
      'version': '1.1.0',
      'buckets': ['bucket-a', 'bucket-b'],
      'robots': [
        {'bucket': 'bucket-a', 'robot_id': 'R-1'},
        {'bucket': 'bucket-b', 'robot_id': 'R-2'},
      ],
      'stage': 'prod',
      'per_page': 2,
      'page': 1,
    });
  });

  testWidgets('empty filters are not sent, the bundle included', (
    tester,
  ) async {
    final sent = await pumpScreen(tester, (r) => pageReply(r, 0));
    await tapKey(tester, 'search-submit');
    expect(bodyOf(sent.single), {'page': 1});
  });

  testWidgets('bundle and per_page are sent as typed', (tester) async {
    final sent = await pumpScreen(
      tester,
      (r) => http.Response('{"error":"invalid_input","message":"bad"}', 400),
    );
    await type(tester, 'search-bundle', '3rd');
    await type(tester, 'search-per-page', 'many');
    await tapKey(tester, 'search-submit');
    expect(bodyOf(sent.single), {
      'bundle': '3rd',
      'per_page': 'many',
      'page': 1,
    });
  });

  testWidgets('paging keeps the last search and a new search is page 1', (
    tester,
  ) async {
    final sent = await pumpScreen(tester, (r) => pageReply(r, 5));
    await type(tester, 'search-bundle', 'novarc-bundle-3rd');
    await type(tester, 'search-per-page', '2');
    await tapKey(tester, 'search-submit');
    expect(find.text('Total: 5, page 1'), findsOneWidget);
    expect(enabled(tester, 'list-previous'), isFalse);
    await type(tester, 'search-bundle', 'novarc-bundle-tig-8');
    await tapKey(tester, 'list-next');
    await tapKey(tester, 'list-next');
    expect(find.text('Total: 5, page 3'), findsOneWidget);
    expect(find.byKey(const Key('search-item')), findsOneWidget);
    expect(enabled(tester, 'list-next'), isFalse);
    expect(bodyOf(sent.last)['bundle'], 'novarc-bundle-3rd');
    await tapKey(tester, 'list-previous');
    expect(find.text('Total: 5, page 2'), findsOneWidget);
    await tapKey(tester, 'search-submit');
    expect(bodyOf(sent.last)['bundle'], 'novarc-bundle-tig-8');
    expect(bodyOf(sent.last)['page'], 1);
    expect(find.text('Total: 5, page 1'), findsOneWidget);
  });

  testWidgets('a total of 0 says that no robot matches', (tester) async {
    await pumpScreen(tester, (r) => pageReply(r, 0));
    await tapKey(tester, 'search-submit');
    expect(find.text('Total: 0, page 1'), findsOneWidget);
    expect(find.text('No robot matches.'), findsOneWidget);
  });

  testWidgets('the API 400 is shown and the form stays usable', (tester) async {
    var refuse = true;
    await pumpScreen(
      tester,
      (r) => refuse
          ? http.Response(
              '{"error":"invalid_input","message":"bundle is required"}',
              400,
            )
          : pageReply(r, 1),
    );
    await tapKey(tester, 'search-submit');
    expect(
      find.text('HTTP 400 invalid_input: bundle is required'),
      findsOneWidget,
    );
    expect(find.text('No robot matches.'), findsNothing);
    refuse = false;
    await type(tester, 'search-bundle', 'novarc-bundle-3rd');
    await tapKey(tester, 'search-submit');
    expect(find.byKey(const Key('error')), findsNothing);
    expect(find.byKey(const Key('search-item')), findsOneWidget);
  });

  testWidgets('an item shows its fields and opens all of them', (tester) async {
    await pumpScreen(tester, (r) => pageReply(r, 1));
    await tapKey(tester, 'search-submit');
    expect(
      find.text(
        'novarc-bundle-3rd:1.1.0, in_catalog true, released true, stage prod\n'
        'snapshot: 2026-12-01T10:00:00Z, last checked: 2026-12-02T10:00:00Z',
      ),
      findsOneWidget,
    );
    expect(find.text('SBOM and release notes'), findsOneWidget);
    await tester.tap(find.text('synthetic-mock:SWR-0'));
    await tester.pumpAndSettle();
    expect(find.text('novarc-bundle-3rd:1.1.0'), findsOneWidget);
    for (final e in robot(0).entries) {
      expect(find.text('${e.key}: ${e.value}'), findsOneWidget);
    }
  });

  testWidgets('a version that is not in the catalog has no stage', (
    tester,
  ) async {
    final item = {
      ...robot(1),
      'in_catalog': false,
      'released': null,
      'stage': null,
      'last_checked': null,
    };
    await pumpScreen(
      tester,
      (r) => http.Response(
        jsonEncode({
          'page': 1,
          'per_page': 50,
          'total': 1,
          'items': [item],
        }),
        200,
      ),
    );
    await tapKey(tester, 'search-submit');
    expect(
      find.text(
        'novarc-bundle-3rd:1.1.0, in_catalog false, released none, stage none\n'
        'snapshot: 2026-12-01T10:00:00Z, last checked: none',
      ),
      findsOneWidget,
    );
  });

  testWidgets('200 items render', (tester) async {
    await pumpScreen(tester, (r) => pageReply(r, 400));
    await type(tester, 'search-per-page', '200');
    await tapKey(tester, 'search-submit');
    expect(find.text('synthetic-mock:SWR-0'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('synthetic-mock:NovAI-199'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('synthetic-mock:NovAI-199'), findsOneWidget);
  });

  testWidgets('the lookup is recorded with its route', (tester) async {
    await pumpScreen(tester, (r) => pageReply(r, 1));
    await tapKey(tester, 'search-submit');
    expect(api.recorder.lookups.single.route, 'POST /proxy/robots/search');
    expect(api.recorder.lookups.single.ok, isTrue);
  });

  testWidgets('a reply that is not JSON shows the unexpected reply error', (
    tester,
  ) async {
    await pumpScreen(tester, (r) => http.Response('nope', 200));
    await tapKey(tester, 'search-submit');
    expect(find.byKey(const Key('error')), findsOneWidget);
  });
}
