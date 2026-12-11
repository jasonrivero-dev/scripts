import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/models.dart';
import 'package:web_test_app/screens/bundle_list.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const local = EndpointInfo(
  name: 'local',
  address: 'http://127.0.0.1:8480',
  kind: 'local',
);

http.Response pageReply(http.Request r, int total) {
  final page = int.parse(r.url.queryParameters['page']!);
  final perPage = int.tryParse(r.url.queryParameters['per_page'] ?? '') ?? 50;
  final start = (page - 1) * perPage;
  final count = (total - start).clamp(0, perPage);
  return http.Response(
    jsonEncode({
      'page': page,
      'per_page': perPage,
      'total': total,
      'items': [
        for (var i = 0; i < count; i++)
          {
            'bundle': 'novarc-bundle-b${start + i}',
            'version': '1.0.${start + i}',
            'stage': 'staging',
            'released': false,
          },
      ],
    }),
    200,
  );
}

Future<List<http.Request>> pumpScreen(
  WidgetTester tester,
  http.Response Function(http.Request) reply,
) async {
  tester.view.physicalSize = const Size(1000, 20000);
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
        body: BundleListScreen(
          client: ApiClient(client, origin),
          endpoint: local,
        ),
      ),
    ),
  );
  return sent;
}

Future<void> tapKey(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(Key(key)));
  await tester.pumpAndSettle();
}

bool enabled(WidgetTester tester, String key) =>
    tester.widget<OutlinedButton>(find.byKey(Key(key))).onPressed != null;

void main() {
  testWidgets('filters appear in the request and empty fields do not', (
    tester,
  ) async {
    final sent = await pumpScreen(tester, (r) => pageReply(r, 3));
    await tester.enterText(
      find.byKey(const Key('list-bundle')),
      'novarc-bundle-luna',
    );
    await tapKey(tester, 'list-released-true');
    await tester.enterText(find.byKey(const Key('list-stage')), 'prod');
    await tester.enterText(find.byKey(const Key('list-per-page')), '2');
    await tapKey(tester, 'list-search');
    expect(sent.single.url.path, '/proxy/bundle-versions');
    expect(sent.single.url.queryParameters, {
      'bundle': 'novarc-bundle-luna',
      'released': 'true',
      'stage': 'prod',
      'per_page': '2',
      'page': '1',
    });
  });

  testWidgets('released false is sent and Any removes the filter', (
    tester,
  ) async {
    final sent = await pumpScreen(tester, (r) => pageReply(r, 3));
    await tapKey(tester, 'list-released-false');
    await tapKey(tester, 'list-search');
    expect(sent.last.url.queryParameters, {'released': 'false', 'page': '1'});
    await tapKey(tester, 'list-released-any');
    await tapKey(tester, 'list-search');
    expect(sent.last.url.queryParameters, {'page': '1'});
  });

  testWidgets('no filters sends only the page', (tester) async {
    final sent = await pumpScreen(tester, (r) => pageReply(r, 3));
    await tapKey(tester, 'list-search');
    expect(sent.single.url.queryParameters, {'page': '1'});
  });

  testWidgets('paging walks to the last page and disables next and previous', (
    tester,
  ) async {
    final sent = await pumpScreen(tester, (r) => pageReply(r, 5));
    await tester.enterText(find.byKey(const Key('list-per-page')), '2');
    await tester.enterText(find.byKey(const Key('list-stage')), 'prod');
    await tapKey(tester, 'list-search');
    expect(find.text('Total: 5, page 1'), findsOneWidget);
    expect(enabled(tester, 'list-previous'), isFalse);
    expect(enabled(tester, 'list-next'), isTrue);
    await tester.enterText(find.byKey(const Key('list-stage')), 'staging');
    await tapKey(tester, 'list-next');
    await tapKey(tester, 'list-next');
    expect(find.text('Total: 5, page 3'), findsOneWidget);
    expect(find.byKey(const Key('list-item')), findsOneWidget);
    expect(enabled(tester, 'list-next'), isFalse);
    expect(enabled(tester, 'list-previous'), isTrue);
    expect(sent.last.url.queryParameters['stage'], 'prod');
    expect(sent.last.url.queryParameters['page'], '3');
    await tapKey(tester, 'list-previous');
    expect(find.text('Total: 5, page 2'), findsOneWidget);
  });

  testWidgets('200 items render', (tester) async {
    await pumpScreen(tester, (r) => pageReply(r, 400));
    await tester.enterText(find.byKey(const Key('list-per-page')), '200');
    await tapKey(tester, 'list-search');
    expect(find.text('Total: 400, page 1'), findsOneWidget);
    expect(find.text('novarc-bundle-b0:1.0.0'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('novarc-bundle-b199:1.0.199'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('novarc-bundle-b199:1.0.199'), findsOneWidget);
  });

  testWidgets('an invalid stage shows the API 400 and keeps the form', (
    tester,
  ) async {
    final sent = await pumpScreen(
      tester,
      (r) => http.Response(
        jsonEncode({'error': 'invalid_input', 'message': 'bad stage'}),
        400,
      ),
    );
    await tester.enterText(find.byKey(const Key('list-stage')), 'nope');
    await tapKey(tester, 'list-search');
    expect(sent.single.url.queryParameters['stage'], 'nope');
    expect(find.text('HTTP 400 invalid_input: bad stage'), findsOneWidget);
    expect(find.byKey(const Key('list-search')), findsOneWidget);
  });

  testWidgets('a reply that is not JSON shows the unexpected reply error', (
    tester,
  ) async {
    await pumpScreen(tester, (r) => http.Response('nope', 200));
    await tapKey(tester, 'list-search');
    expect(find.byKey(const Key('error')), findsOneWidget);
  });
}
