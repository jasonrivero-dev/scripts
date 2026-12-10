import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/diagnostics/panel.dart';
import 'package:web_test_app/diagnostics/recorder.dart';
import 'package:web_test_app/diagnostics/stats.dart';
import 'package:web_test_app/models.dart';
import 'package:web_test_app/screens/bundle_batch.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const tokenLike = 'eyJ.fake-token-value.sig';
const route = 'GET /proxy/bundle-versions';

Lookup lookup(
  double ms, {
  bool ok = true,
  String r = route,
  ReplyFacts? facts,
}) => Lookup(route: r, browserMs: ms, ok: ok, facts: facts);

const sampleFacts = ReplyFacts(
  status: 200,
  contentType: 'application/json',
  length: 1234,
  serverTiming: 'token;dur=0.1, api;dur=9.4, total;dur=9.9',
  upstreamRequest:
      'GET /bundle-versions query=page,per_page body=0 auth=present',
);

void main() {
  group('parseServerTiming', () {
    test('reads the three phases', () {
      expect(parseServerTiming('token;dur=0.1, api;dur=9.4, total;dur=9.9'), {
        'token': 0.1,
        'api': 9.4,
        'total': 9.9,
      });
    });

    test('leaves out a phase that is missing and ignores bad text', () {
      expect(parseServerTiming('total;dur=2.5'), {'total': 2.5});
      expect(parseServerTiming('nonsense'), isEmpty);
      expect(parseServerTiming(null), isEmpty);
    });
  });

  group('computeStats', () {
    test('known set: count, errors, min, average, p95, max', () {
      final stats = computeStats([
        for (var i = 1; i <= 20; i++) lookup(i.toDouble(), ok: i != 3),
      ]).single;
      expect(stats.route, route);
      expect(stats.count, 20);
      expect(stats.errors, 1);
      expect(stats.min, 1);
      expect(stats.average, 10.5);
      expect(stats.p95, 19);
      expect(stats.max, 20);
    });

    test('one item: every value is that item', () {
      final stats = computeStats([lookup(7.5)]).single;
      expect([
        stats.min,
        stats.average,
        stats.p95,
        stats.max,
      ], everyElement(7.5));
      expect(stats.count, 1);
      expect(stats.errors, 0);
    });

    test('one row per route', () {
      final stats = computeStats([
        lookup(1),
        lookup(2, r: 'POST /proxy/robots/batch'),
        lookup(3),
      ]);
      expect(stats.map((s) => s.route), [route, 'POST /proxy/robots/batch']);
      expect(stats.first.count, 2);
    });
  });

  test('the recorder keeps the last 100 lookups', () {
    final recorder = Recorder();
    for (var i = 0; i < 105; i++) {
      recorder.add(lookup(i.toDouble()));
    }
    expect(recorder.lookups.length, maxLookups);
    expect(recorder.lookups.first.browserMs, 5);
    expect(recorder.lookups.last.browserMs, 104);
  });

  group('diagnostics panel', () {
    Future<Recorder> pumpPanel(WidgetTester tester) async {
      final recorder = Recorder()
        ..add(lookup(12.34, facts: sampleFacts))
        ..add(lookup(20, ok: false));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DiagnosticsPanel(recorder: recorder),
            ),
          ),
        ),
      );
      return recorder;
    }

    Future<void> toggle(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
    }

    testWidgets('everything is hidden until a checkbox is on', (tester) async {
      await pumpPanel(tester);
      expect(find.textContaining('browser'), findsNothing);
      expect(find.textContaining('sent:'), findsNothing);
      expect(find.byKey(const Key('diag-stats')), findsNothing);
    });

    testWidgets('the Timing checkbox shows and hides the times', (
      tester,
    ) async {
      await pumpPanel(tester);
      await toggle(tester, 'diag-timing');
      expect(
        find.text('browser 12.3 ms; token 0.1, api 9.4, total 9.9 ms'),
        findsOneWidget,
      );
      expect(
        find.text('browser 20.0 ms; token -, api -, total - ms'),
        findsOneWidget,
      );
      expect(find.textContaining('sent:'), findsNothing);
      await toggle(tester, 'diag-timing');
      expect(find.textContaining('browser'), findsNothing);
    });

    testWidgets(
      'the Request details checkbox shows and hides the request and reply',
      (tester) async {
        await pumpPanel(tester);
        await toggle(tester, 'diag-details');
        expect(
          find.text(
            'sent: GET /bundle-versions query=page,per_page body=0 auth=present; '
            'reply: 200 application/json 1234 bytes',
          ),
          findsOneWidget,
        );
        expect(find.text(noReplyText), findsOneWidget);
        expect(find.textContaining('browser'), findsNothing);
        await toggle(tester, 'diag-details');
        expect(find.textContaining('sent:'), findsNothing);
      },
    );

    testWidgets('the Statistics checkbox shows and hides the table', (
      tester,
    ) async {
      await pumpPanel(tester);
      await toggle(tester, 'diag-statistics');
      expect(
        find.text(
          '$route: count 2, errors 1, min 12.3, avg 16.2, p95 20.0, max 20.0 ms',
        ),
        findsOneWidget,
      );
      await toggle(tester, 'diag-statistics');
      expect(find.byKey(const Key('diag-stats')), findsNothing);
    });
  });

  testWidgets('a real lookup is recorded and no token value is shown', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = ApiClient(
      MockClient(
        (r) async => http.Response(
          jsonEncode({'found': [], 'not_found': []}),
          200,
          headers: {
            'content-type': 'application/json',
            'server-timing': 'token;dur=0.2, api;dur=8.0, total;dur=8.5',
            'x-upstream-request':
                'POST /bundle-versions/batch query= body=60 auth=present',
            'x-token': tokenLike,
          },
        ),
      ),
      origin,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(child: BundleBatchScreen(client: client)),
              DiagnosticsPanel(recorder: client.recorder),
            ],
          ),
        ),
      ),
    );
    await tester.enterText(find.byKey(const Key('batch-input')), 'luna:1');
    await tester.tap(find.byKey(const Key('batch-submit')));
    await tester.pumpAndSettle();
    final recorded = client.recorder.lookups.single;
    expect(recorded.route, 'POST /proxy/bundle-versions/batch');
    expect(recorded.ok, isTrue);
    expect(recorded.serverTiming['api'], 8.0);
    for (final key in ['diag-timing', 'diag-details', 'diag-statistics']) {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
    }
    expect(find.textContaining('api 8.0'), findsOneWidget);
    expect(find.textContaining('auth=present'), findsOneWidget);
    expect(find.textContaining(tokenLike), findsNothing);
  });
}
