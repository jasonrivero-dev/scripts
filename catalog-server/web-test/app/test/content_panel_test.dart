import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_test_app/api_client.dart';
import 'package:web_test_app/screens/bundle_batch.dart';
import 'package:web_test_app/screens/bundle_list.dart';
import 'package:web_test_app/screens/robot_search.dart';
import 'package:web_test_app/screens/robots.dart';
import 'package:web_test_app/widgets/content_panel.dart';

final origin = Uri.parse('http://127.0.0.1:8490/');
const bundle = 'novarc-bundle-a';
const version = '1.0.0';
const record = {'bundle': bundle, 'version': version, 'components': []};
const note = {
  'text': '**Bold** <b>html</b>\n\n- first',
  'author': 'Test Author',
  'date_added': '2026-12-24T19:48:13.817290Z',
};
final sbom = {
  'bomFormat': 'CycloneDX',
  'components': [
    for (var i = 0; i < 1500; i++) {'name': 'part-$i', 'version': '1.$i'},
  ],
};

http.Response json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

Map<String, Object?> content(Object? note, Object? sbom) => {
  'found': [
    {...record, 'release_notes': note, 'sbom': sbom},
  ],
  'not_found': [],
};

class Api {
  Api(this.lookup, this.reply);

  final Object lookup;
  http.Response Function() reply;
  final asked = <Map<String, dynamic>>[];

  ApiClient client() => ApiClient(
    MockClient((r) async {
      final body = r.body.isEmpty ? null : jsonDecode(r.body);
      if (body is Map<String, dynamic> && body.containsKey('include')) {
        expect(r.url.path, batchPath);
        asked.add(body);
        return reply();
      }
      return json(lookup);
    }),
    origin,
  );
}

Future<void> pump(
  WidgetTester tester,
  Widget screen,
  String submitKey, {
  String? inputKey,
}) async {
  tester.view.physicalSize = const Size(1000, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: screen)));
  if (inputKey != null) {
    await tester.enterText(find.byKey(Key(inputKey)), 'x:1');
  }
  await tester.tap(find.byKey(Key(submitKey)));
  await tester.pumpAndSettle();
}

Future<Api> openOnBatch(
  WidgetTester tester,
  http.Response Function() reply,
) async {
  final api = Api({
    'found': [record],
    'not_found': [],
  }, reply);
  await pump(
    tester,
    BundleBatchScreen(client: api.client()),
    'batch-submit',
    inputKey: 'batch-input',
  );
  expect(api.asked, isEmpty);
  await toggle(tester);
  return api;
}

Future<void> toggle(WidgetTester tester) async {
  await tester.tap(find.text(contentTitle));
  await tester.pumpAndSettle();
}

const page = {'page': 1, 'per_page': 50, 'total': 1};

void main() {
  final screens = {
    'batch': (
      {
        'found': [record],
        'not_found': [],
      },
      (ApiClient c) => BundleBatchScreen(client: c) as Widget,
      'batch-submit',
      'batch-input',
    ),
    'list': (
      {
        ...page,
        'items': [record],
      },
      (ApiClient c) => BundleListScreen(client: c) as Widget,
      'list-search',
      null,
    ),
    'robots': (
      {
        'found': [
          {
            'bucket': 'b',
            'robot_id': 'R-1',
            'bundles': [
              {'package': bundle, 'version': version, 'in_catalog': true},
            ],
          },
        ],
        'not_found': [],
      },
      (ApiClient c) => RobotsScreen(client: c) as Widget,
      'robots-submit',
      'robots-input',
    ),
    'search': (
      {
        ...page,
        'items': [
          {
            'bucket': 'b',
            'robot_id': 'R-1',
            'package': bundle,
            'version': version,
          },
        ],
      },
      (ApiClient c) => RobotSearchScreen(client: c) as Widget,
      'search-submit',
      null,
    ),
  };

  for (final MapEntry(key: name, value: (lookup, screen, submit, input))
      in screens.entries) {
    testWidgets('$name screen: opening the panel asks for that version', (
      tester,
    ) async {
      final api = Api(lookup, () => json(content(note, sbom)));
      await pump(tester, screen(api.client()), submit, inputKey: input);
      expect(api.asked, isEmpty);
      await toggle(tester);
      expect(api.asked, [
        {
          'pairs': [
            {'bundle': bundle, 'version': version},
          ],
          'include': ['release_notes', 'sbom'],
        },
      ]);
      expect(find.byKey(const Key('release-note-text')), findsOneWidget);
      expect(find.text('SBOM, 1500 parts'), findsOneWidget);
    });
  }

  testWidgets('the note is shown as written, with author and date', (
    tester,
  ) async {
    await openOnBatch(tester, () => json(content(note, null)));
    expect(find.text(note['text']!), findsOneWidget);
    expect(
      find.text(
        'Release notes, author: Test Author, '
        'added: 2026-12-24T19:48:13.817290Z',
      ),
      findsOneWidget,
    );
    expect(find.text(noSbomText), findsOneWidget);
  });

  testWidgets('a long SBOM builds only the rows in view and scrolls', (
    tester,
  ) async {
    await openOnBatch(tester, () => json(content(null, sbom)));
    expect(find.text(noNoteText), findsOneWidget);
    expect(find.text('part-0 1.0'), findsOneWidget);
    expect(find.text('part-1499 1.1499'), findsNothing);
    await tester.drag(
      find.byKey(const Key('sbom-parts')),
      const Offset(0, -40000),
    );
    await tester.pumpAndSettle();
    expect(find.text('part-1499 1.1499'), findsOneWidget);
  });

  testWidgets('another SBOM format and a version that is not stored', (
    tester,
  ) async {
    final api = await openOnBatch(
      tester,
      () => json(content(null, {'spdxVersion': 'SPDX-2.3'})),
    );
    expect(find.text(unknownSbomText), findsOneWidget);
    api.reply = () => json({
      'found': [],
      'not_found': [record],
    });
    await tester.tap(find.byKey(const Key('batch-submit')));
    await tester.pumpAndSettle();
    await toggle(tester);
    expect(find.text(notInCatalogText), findsOneWidget);
  });

  testWidgets('closing and opening asks once, a new lookup asks again', (
    tester,
  ) async {
    final api = await openOnBatch(tester, () => json(content(note, null)));
    await toggle(tester);
    await toggle(tester);
    expect(api.asked, hasLength(1));
    await tester.tap(find.byKey(const Key('batch-submit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('release-note-text')), findsNothing);
    await toggle(tester);
    expect(api.asked, hasLength(2));
  });

  testWidgets('an API error is shown and opening again retries', (
    tester,
  ) async {
    final api = await openOnBatch(
      tester,
      () => json({'error': 'bad_request', 'message': 'no'}, 400),
    );
    expect(find.text('HTTP 400 bad_request: no'), findsOneWidget);
    api.reply = () => json(content(note, null));
    await toggle(tester);
    await toggle(tester);
    expect(find.byKey(const Key('error')), findsNothing);
    expect(find.byKey(const Key('release-note-text')), findsOneWidget);
  });

  testWidgets('a reply without the asked fields is unexpected', (tester) async {
    await openOnBatch(
      tester,
      () => json({
        'found': [record],
        'not_found': [],
      }),
    );
    expect(
      find.text('HTTP 200: The reply was not the expected JSON.'),
      findsOneWidget,
    );
  });

  testWidgets('the request is one line in Diagnostics', (tester) async {
    final api = Api({
      'found': [record],
      'not_found': [],
    }, () => json(content(note, null)));
    final client = api.client();
    await pump(
      tester,
      BundleBatchScreen(client: client),
      'batch-submit',
      inputKey: 'batch-input',
    );
    final before = client.recorder.lookups.length;
    await toggle(tester);
    expect(client.recorder.lookups.length, before + 1);
    expect(client.recorder.lookups.last.route, 'POST $batchPath');
  });
}
