import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/screens/bundle_batch.dart';
import 'package:web_test_app/screens/bundle_list.dart';
import 'package:web_test_app/screens/robots.dart';
import 'package:web_test_app/widgets/record_dialog.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');

const record = {
  'bundle': 'novarc-bundle-luna-7',
  'version': '7.0.2',
  'display_name': null,
  'platform': 'linux',
  'released': false,
  'stage': 'staging',
  'has_sbom': false,
  'components': [
    {'package': 'novarc-ai-nn', 'pinned_version': '5.1.0', 'extends': null},
  ],
};

Future<ApiClient> pump(
  WidgetTester tester,
  Widget Function(ApiClient) screen,
  Object body,
) async {
  tester.view.physicalSize = const Size(1000, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final client = ApiClient(
    MockClient((r) async => http.Response(jsonEncode(body), 200)),
    origin,
  );
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: screen(client))));
  return client;
}

void expectEveryField(WidgetTester tester) {
  for (final entry in record.entries) {
    final value = entry.value is List
        ? jsonEncode(entry.value)
        : '${entry.value}';
    expect(
      find.text('${entry.key}: $value'),
      findsOneWidget,
      reason: entry.key,
    );
  }
}

void main() {
  testWidgets('the batch screen opens a found record with every field', (
    tester,
  ) async {
    await pump(tester, (c) => BundleBatchScreen(client: c), {
      'found': [record],
      'not_found': [],
    });
    await tester.enterText(
      find.byKey(const Key('batch-input')),
      'luna-7:7.0.2',
    );
    await tester.tap(find.byKey(const Key('batch-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('novarc-bundle-luna-7:7.0.2'));
    await tester.pumpAndSettle();
    expectEveryField(tester);
    await tester.tap(find.text(closeLabel));
    await tester.pumpAndSettle();
    expect(find.text('platform: linux'), findsNothing);
  });

  testWidgets('the list screen opens an item and shows its raw JSON', (
    tester,
  ) async {
    await pump(tester, (c) => BundleListScreen(client: c), {
      'page': 1,
      'per_page': 50,
      'total': 1,
      'items': [record],
    });
    await tester.tap(find.byKey(const Key('list-search')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('novarc-bundle-luna-7:7.0.2'));
    await tester.pumpAndSettle();
    expectEveryField(tester);
    await tester.tap(find.byKey(const Key('raw-toggle')).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('"platform": "linux"'), findsOneWidget);
  });

  testWidgets('the robot screen opens a bundle record; no record, no link', (
    tester,
  ) async {
    await pump(tester, (c) => RobotsScreen(client: c), {
      'found': [
        {
          'bucket': 'b',
          'robot_id': 'R-1',
          'report_outcome': 'ok',
          'snapshot_at': null,
          'last_checked': null,
          'bundles': [
            {
              'package': 'novarc-bundle-luna-7',
              'version': '7.0.2',
              'in_catalog': true,
              'record': record,
              'components': [],
            },
            {
              'package': 'novarc-bundle-old',
              'version': '1.0.0',
              'in_catalog': false,
              'record': null,
              'components': [],
            },
          ],
          'other_packages': [],
        },
      ],
      'not_found': [],
    });
    await tester.enterText(find.byKey(const Key('robots-input')), 'R-1');
    await tester.tap(find.byKey(const Key('robots-submit')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('novarc-bundle-old:1.0.0, in_catalog false'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('novarc-bundle-luna-7:7.0.2, in_catalog true'));
    await tester.pumpAndSettle();
    expectEveryField(tester);
  });

  testWidgets('each screen shows the whole reply as raw JSON on demand', (
    tester,
  ) async {
    await pump(tester, (c) => BundleBatchScreen(client: c), {
      'found': [],
      'not_found': [
        {'bundle': 'novarc-bundle-x', 'version': '1'},
      ],
    });
    await tester.enterText(find.byKey(const Key('batch-input')), 'x:1');
    await tester.tap(find.byKey(const Key('batch-submit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('raw-text')), findsNothing);
    await tester.tap(find.byKey(const Key('raw-toggle')));
    await tester.pumpAndSettle();
    expect(find.textContaining('"not_found": ['), findsOneWidget);
  });
}
